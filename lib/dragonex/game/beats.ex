defmodule Dragonex.Game.Beats do
  @moduledoc """
  Beat launching: everything that kicks an agent turn (DM, AI PC, human
  intent) or a TurnMaster beat as a supervised Task, plus the turn markers and
  intent consumption that lead into a beat.

  Extracted from `Dragonex.Game`. These functions run inside the Game
  GenServer's process and return the mutated state (single-writer). The
  Task result arrives at the Game's `handle_info({ref, result})` and is
  settled by `Dragonex.Game.Settlement`.
  """

  alias Dragonex.Game.SessionState
  alias Dragonex.{Brief, Games, Intents}

  alias Dragonex.Game.{
    Beat,
    Conversations,
    Instructions,
    Participants,
    Persistence,
    Turnmaster
  }

  alias Dragonex.TurnMaster
  alias Dragonex.GameAI.RunPolicy
  alias ExAgent.Session.SharedState

  def generate_turn_id do
    # 8 random hex chars — enough to be unique per turn within a partida, short
    # enough to read in a debug log.
    :crypto.strong_rand_bytes(4) |> Base.encode16(case: :lower)
  end

  def append_turn_marker(game_id, actor, turn_id, world) do
    if Dragonex.Game.ToolReplay.turn_id(world, actor) == turn_id do
      :ok
    else
      {:ok, _} =
        Games.append_event(
          game_id,
          :turn,
          actor,
          "all",
          %{
            turn_id: turn_id,
            round: world.round,
            phase: world.phase,
            turn_kind: world.turn_kind,
            kind: :start
          }
          |> put_combatant(actor, world)
        )
    end
  end

  # A DM combat turn belongs to a monster or NPC; the table names it instead
  # of a generic «Turno del DM».
  # Humans who declared since the DM's previous turn: this DM turn narrates
  # their outcome, which the puppet strip must not erase (r8 mill #239).
  defp resolving_humans(state, "dm", events) do
    events
    |> Enum.sort_by(& &1.seq, :desc)
    |> Enum.drop_while(&(&1.type == :turn and &1.actor == "dm"))
    |> Enum.take_while(&(not (&1.type == :turn and &1.actor == "dm")))
    |> Enum.flat_map(fn
      %{type: :action, actor: actor} = _event ->
        if Participants.human?(state, actor), do: [actor], else: []

      # r14 F-4: the engine woke a stable PC; the DM narrating them opening
      # their eyes is the resolution it was ordered to give, not puppeting.
      %{type: :system, payload: payload} ->
        case payload[:woke] || payload["woke"] do
          name when is_binary(name) and name != "" -> [name]
          _ -> []
        end

      _ ->
        []
    end)
    |> Enum.uniq()
  end

  defp resolving_humans(_state, _participant, _events), do: []

  defp put_combatant(payload, "dm", %{phase: :combat, current_combatant: name})
       when is_binary(name) and name != "",
       do: Map.put(payload, :combatant, name)

  defp put_combatant(payload, _actor, _world), do: payload

  # Consume a participant's pending intent: log the action, run the beat, clear
  # the intent (durable). Used both by `declare` (live) and the loop (queued).
  def consume_intent(state, participant, turn_id, world) do
    text = Intents.text(Map.get(state.intents, participant))
    intents = Map.delete(state.intents, participant)
    state = %{state | intents: intents}

    payload = %{
      text: text,
      turn_id: turn_id,
      round: world.round,
      phase: world.phase
    }

    payload =
      if world.phase == :exploration and Dragonex.Game.SceneRefresh.movement_declared?(text),
        do: Map.put(payload, :scene_before, world.scene),
        else: payload

    seconds = Dragonex.WaitDeclaration.seconds(text)

    payload =
      if seconds && world.phase == :exploration && world.conversation == nil &&
           Participants.human?(state, participant) && not Participants.ai_pc?(state, participant) &&
           not state.pending_mini do
        Map.merge(payload, %{wait_seconds: seconds, clock_before: world.elapsed_seconds})
      else
        payload
      end

    {:ok, _} =
      Games.append_event(state.game_id, :action, participant, "all", payload)

    Games.save_intents(state.game_id, intents)
    world = Conversations.register_declared_question(state, participant, text, world)

    state =
      run_beat(
        state,
        participant,
        Instructions.human_instruction(participant, text, Map.get(world, :conversation)),
        turn_id,
        world,
        %{max_token_retries: 0, transient_retries: 0},
        literal_speech: literal_human_speech(state, participant, text, world, payload)
      )

    %{state | status: :running}
  end

  # The engine already owns registered informative questions and reserved waits.
  # Publish the player's words, never confirmation of elapsed time.
  # Extra actions, interruptions and mini-turns still need the human's tools.
  defp literal_human_speech(state, participant, text, world, payload) do
    Conversations.literal_pc_speech(state, participant, text, world) ||
      Conversations.literal_npc_speech(state, participant, text, world) ||
      if Map.has_key?(payload, :wait_seconds) and world.conversation == nil and
           not state.tm_reeval and not state.last_was_mini and
           state.interrupted in [nil, ""] do
        Dragonex.WaitDeclaration.literal_speech(text)
      end
  end

  # Launch one beat as `participant` in a supervised Task. The GenServer stays
  # responsive; the result arrives via handle_info({ref, result}).
  #
  # The beat context (`turn_id`, `round`, `phase`) is threaded through `deps`
  # so the `Dragonex.Events` capability can attach it to every event it
  # publishes mid-beat, and the `RollLog.on_close` callback can do the same
  # for standalone rolls. Advertised tools buffer groups until Game saves
  # their effect or successful result. Both publish live via PubSub — the chat
  # fills in as the beat unfolds, not collapsed at the end.
  def run_beat(
        %{session: session, roller: roller, game_id: game_id} = state,
        participant,
        instruction,
        turn_id,
        world,
        retries \\ %{max_token_retries: 0, transient_retries: 0},
        opts \\ []
      ) do
    # `retries` is threaded in from handle_beat_result so a retried beat keeps
    # its retry budget honest — a max_tokens retry that then fails with a 503
    # still gets its full transient-retry budget, and a transient retry that
    # then runs long still gets one max_tokens nudge. First attempts pass the
    # default zeroed map.

    restored = Dragonex.Game.ToolReplay.restore(world, participant)
    restored = if restored && restored.turn_id == turn_id, do: restored, else: nil

    # A retry can precede the first durable tool or speech receipt. The first
    # attempt already consumed pending_mini, so retain its kind explicitly.
    mini =
      if restored,
        do: restored.mini_turn,
        else: Map.get(retries, :mini_turn, state.pending_mini == true)

    manual? =
      Participants.human?(state, participant) and not Participants.ai_pc?(state, participant)

    death_save_required =
      cond do
        restored -> restored.death_save_required
        Map.has_key?(retries, :death_save_required) -> retries.death_save_required
        true -> Dragonex.Game.DeathSaveResolution.required?(world, participant, manual?, mini)
      end

    results = Map.get(retries, :tool_results, if(restored, do: restored.tool_results, else: %{}))
    completed = if restored, do: Games.completed_narration(game_id, participant, turn_id)

    world =
      if is_nil(restored) and Map.get(world, :actor_checkpoint) != nil do
        Dragonex.Game.ToolReplay.clear(state)
        Dragonex.Game.Persistence.persist(state, state.status)
        SessionState.world!(session)
      else
        world
      end

    game_owner = self()
    agent = agent_for(state, participant)
    # name -> :ai | :human, so the DM knows who auto-acts and who waits for input.
    kinds = state.participants |> Map.new(fn {n, p} -> {n, p.kind} end)
    events = Games.recent_events(game_id, 400)
    wait_resolution = Dragonex.Game.WaitResolution.request(participant, world, events)
    npc_memory_resolution = Dragonex.Game.NPCMemoryResolution.request(participant, world)

    inventory_resolution =
      cond do
        restored && Map.has_key?(restored, :inventory_resolution) ->
          restored.inventory_resolution

        Map.has_key?(retries, :inventory_resolution) ->
          retries.inventory_resolution

        restored && not Map.has_key?(world.actor_checkpoint || %{}, "inventory_resolution") ->
          Dragonex.Game.InventoryResolution.legacy_request(participant, world, events)

        true ->
          Dragonex.Game.InventoryResolution.request(participant, world, events)
      end

    literal = Keyword.get(opts, :literal_speech)

    # The resolver can choose tools, but a manual player's voice comes from
    # their durable action, never from the model. Re-read the exact turn on
    # retries/recovery; a nearby declaration or an autoplay beat is not a source.
    declaration =
      if Participants.human?(state, participant) and
           not Participants.ai_pc?(state, participant) and is_nil(literal),
         do: Games.declaration_for_turn(game_id, participant, turn_id)

    older_rolls =
      if is_nil(completed) and (not is_binary(literal) or literal == "") do
        case events do
          [%{seq: seq} | _] when seq > 1 -> Games.rolls_before(game_id, seq, participant)
          _ -> []
        end
      else
        []
      end

    archive = Dragonex.History.roll_archive(events, older_rolls, participant)

    prompt =
      Brief.turn_prompt(world, participant, instruction, "dm", kinds) <>
        Dragonex.Game.DeathSaveResolution.instruction(death_save_required, participant) <>
        Dragonex.Game.WaitResolution.instruction(wait_resolution, world, turn_id) <>
        if(archive == "", do: "", else: "\n\n" <> archive) <>
        Instructions.inventory_instruction(world, participant, events) <>
        Instructions.fact_instruction(world, participant) <>
        Instructions.testimony_instruction(world, participant) <>
        Dragonex.Game.NPCMemoryResolution.instruction(npc_memory_resolution) <>
        Dragonex.Game.InventoryResolution.instruction(inventory_resolution) <>
        if(kinds[participant] == :ai,
          do: Dragonex.PCAgent.response_guidance(world, participant, events),
          else: ""
        )

    shared = SharedState.new(session, participant)

    beat = %{
      game_id: game_id,
      turn_id: turn_id,
      actor: participant,
      round: world.round,
      phase: world.phase,
      death_save_required: death_save_required,
      pc_names: Participants.pc_names(world),
      character_names: Map.keys(world.characters),
      wait_resolution: wait_resolution,
      npc_memory_resolution: npc_memory_resolution,
      inventory_resolution: inventory_resolution,
      human_declaration: declaration,
      wait_for_human: wait_for_human?(state, participant, world),
      resolving: resolving_humans(state, participant, events),
      echo_of: dm_echo_sources(participant, turn_id, events),
      narration_retries: Map.get(retries, :narration_retries, 0)
    }

    # Standalone groups → persisted as a :dice event (with turn_id) + PubSub.
    # ToolReplay scopes advertised tools to deferred RollLogs; their groups
    # are saved with the World checkpoint by Persistence instead.
    # Captured here (in the Game's process) so the closure carries
    # `beat`, then invoked from inside the beat Task via the recorder.
    on_roll_closed = fn entry ->
      if Process.alive?(game_owner) do
        payload = Map.merge(entry, %{turn_id: turn_id, round: world.round, phase: world.phase})
        {:ok, _} = Games.append_event(game_id, :dice, participant, "all", payload)
        Persistence.broadcast_roll_group(game_id, entry)
        Persistence.broadcast_updated(game_id)
      end
    end

    # Reconstruct the SHARED conversation history from the partida's timeline
    # so every agent (DM + each AI PC) reads what everyone else did — not just
    # its own turns. This is the single source of cross-agent coherence: Vex
    # sees what Lyra narrated, the DM reads Vex's declared intent verbatim,
    # and the rolling dice outcomes are visible to all. Threading this through
    # as :message_history OVERRIDES the Server's per-agent accumulation, so
    # the Server becomes a stateless runner with the Game owning context.
    # AgentInstructions adds that agent's current role to the actual request
    # after compaction; exAgent does not prepend it to a nonempty history.
    shared_history = Dragonex.History.import_events(events, participant)

    table_locale = Dragonex.I18n.locale()

    task =
      Task.Supervisor.async_nolink(ExAgent.TaskSupervisor, fn ->
        # Tasks do not inherit the table language.
        Dragonex.I18n.put_locale(table_locale)
        Dragonex.Game.RunLifecycle.watch([game_owner], [self()])
        beat_owner = self()
        # Real providers may use streaming transport. Raw deltas remain
        # private; only explicit narrate and validated final_result publish.
        stream? = stream_text_for(state.model)

        # One recorder per beat (linked to this Task, so it can never outlive it).
        # It is addressed by pid, so it crosses the process boundary between this
        # beat Task and ExAgent's run Task / parallel tool tasks unscathed.
        {:ok, recorder} =
          Dragonex.RollLog.start(
            on_close: fn entry ->
              if Process.alive?(beat_owner), do: on_roll_closed.(entry)
            end
          )

        manual_roller = fn who, kind, reason, dice_sides ->
          Dragonex.Game.request_manual_roll(game_owner, who, kind, reason, dice_sides)
        end

        roll_log = %Dragonex.RollLog{
          base: roller,
          recorder: recorder,
          manual: manual_roller,
          actor: participant
        }

        # PCs controlados por una persona real (incluso en auto-play). La tool
        # `level_up` los excluye: un jugador humano sube siempre desde su ficha.
        human_pcs =
          for {name, %{kind: :human}} <- state.participants, into: MapSet.new(), do: name

        deps = %{
          game_owner: game_owner,
          beat_owner: beat_owner,
          state: shared,
          roller: roller,
          roll_log: roll_log,
          beat: beat,
          participant_kinds: kinds,
          model_retry: Map.get(retries, :model_retry),
          human_pcs: human_pcs,
          locale: table_locale
        }

        # A response already published before settlement failed is final.
        # Resume its bookkeeping without another model request or publication;
        # earlier speech alongside tools remains in the timeline as written.
        result =
          cond do
            completed ->
              {:ok, completed, [], nil}

            is_binary(literal) and literal != "" ->
              case Dragonex.Events.publish_completed_speech(deps, literal) do
                {:ok, speech} -> {:ok, speech, [], nil}
                {:error, reason} -> {:error, {:narration_contract, reason}}
              end

            true ->
              manual_margin_ms =
                if Dragonex.Game.ManualDice.active?(state), do: 120_000, else: 0

              case Dragonex.Narration.Preview.chat(agent, prompt,
                     deps: deps,
                     deadline:
                       RunPolicy.deadline(
                         if Map.has_key?(state.pc_agents, participant), do: :pc, else: :dm
                       ) + manual_margin_ms,
                     stream_text: stream?,
                     message_history: shared_history
                   )
                   |> Dragonex.Game.Trace.record(game_id, participant, prompt) do
                {:ok, %{usage: usage} = result} ->
                  case Dragonex.Narration.Contract.publish_result(result, deps) do
                    {:ok, narration} ->
                      {:ok, narration, Dragonex.RollLog.entries(recorder), usage}

                    {:error, reason} ->
                      {:error, reason}
                  end

                {:error, reason} ->
                  {:error, reason}
              end
          end

        Dragonex.RollLog.stop(recorder)

        case result do
          {:ok, narration, rolls, usage} ->
            refresh =
              Dragonex.Game.SceneRefresh.after_beat(state, participant, game_owner,
                turn_id: turn_id,
                wait_before: world,
                wait_resolution: wait_resolution
              )

            case refresh do
              {:error, {:usage_limit_exceeded, :budget_cents, _}} = denied -> denied
              _ -> {:ok, narration, rolls, usage, refresh}
            end

          error ->
            error
        end
      end)

    state = %{
      state
      | pending_mini: false,
        busy: %Beat{
          ref: task.ref,
          pid: task.pid,
          participant: participant,
          phase: if(restored, do: restored.phase, else: world.phase),
          turn_id: turn_id,
          instruction: instruction,
          kind: :actor,
          mini_turn: mini,
          death_save_required: death_save_required,
          wait_resolution: wait_resolution,
          inventory_resolution: inventory_resolution,
          inventory_scene_before:
            if(restored,
              do: restored.inventory_scene_before,
              else: %{
                "pending" => world.scene_refresh_pending,
                "fingerprint" => Dragonex.Rules.Inventory.scene_fingerprint(world)
              }
            ),
          tool_results: results,
          replay_results: results,
          legacy_attack_keys: if(restored, do: restored.legacy_attack_keys, else: MapSet.new()),
          max_token_retries: retries.max_token_retries,
          transient_retries: retries.transient_retries,
          narration_retries: Map.get(retries, :narration_retries, 0),
          enemies_before:
            if(restored, do: restored.enemies_before, else: Dragonex.World.living_enemies(world))
        }
    }

    Persistence.broadcast_updated(state)
    state
  end

  # Select the right agent for a turn: AI PCs have their own agent; everything
  # else (DM beats, monster turns) goes to the DM agent. TurnMaster is its own
  # server and is launched via `run_turnmaster_beat/4`, not this helper.
  defp agent_for(%{dm: dm, pc_agents: pc_agents}, name) do
    Map.get(pc_agents, name, dm)
  end

  # --------------------------------------------------------------- TurnMaster

  def run_turnmaster_beat(
        state,
        turn_id,
        world,
        retries \\ %{max_token_retries: 0, transient_retries: 0}
      ) do
    names = state.participants |> Map.keys() |> Enum.sort()
    prompt_body = Brief.turnmaster_brief(world, state.last_actor, names, state.intents)

    instruction =
      TurnMaster.instruction(state.last_actor, world,
        participants: names,
        nudge: state.tm_nudge,
        interrupted: state.interrupted,
        exploration: Turnmaster.exploration_context(state, world),
        pending_intents: state.intents
      )

    prompt = "WORLD:\n#{prompt_body}\n\n#{instruction}"
    game_owner = self()

    table_locale = Dragonex.I18n.locale()

    task =
      Task.Supervisor.async_nolink(ExAgent.TaskSupervisor, fn ->
        # Tasks do not inherit the table language.
        Dragonex.I18n.put_locale(table_locale)
        Dragonex.Game.RunLifecycle.watch([game_owner], [self()])

        deps = %{
          game_owner: game_owner,
          beat_owner: self(),
          world: world,
          participants: names,
          model_retry: Map.get(retries, :model_retry),
          locale: table_locale
        }

        case Dragonex.Agent.chat(state.turnmaster, prompt,
               deps: deps,
               deadline: RunPolicy.deadline(:turnmaster),
               stream_text: false,
               message_history: []
             ) do
          {:ok, %{output: decision, usage: usage}} ->
            {:ok, decision, usage}

          {:error, %ExAgent.RunError{partial: partial} = error} ->
            calls =
              for %ExAgent.Message.Response{} = response <- partial.new_messages,
                  call <- ExAgent.Message.Response.tool_calls(response),
                  do: %{tool: call.tool_name, args: call.args}

            if calls == [] and match?({:output_retries_exhausted, _}, error.reason) do
              {:ok, nil, partial.usage}
            else
              {:error, error, Enum.take(calls, -5)}
            end

          error ->
            error
        end
      end)

    state = %{
      state
      | busy: %Beat{
          ref: task.ref,
          pid: task.pid,
          participant: "turnmaster",
          phase: world.phase,
          turn_id: turn_id,
          instruction: instruction,
          kind: :turnmaster,
          stage: :turnmaster,
          max_token_retries: retries.max_token_retries,
          transient_retries: retries.transient_retries,
          enemies_before: MapSet.new()
        }
    }

    Persistence.broadcast_updated(state)
    state
  end

  # Token streaming is only meaningful for real HTTP-backed providers. The
  # in-process Test model can't propagate its mutated script index back through
  # `request_stream`, so streaming it would loop on the same script item
  # forever. Anything that isn't the Test model gets the live-preview path.
  defp stream_text_for(%Dragonex.GameAI.OwnKeyModel{inner: model}), do: stream_text_for(model)
  defp stream_text_for(%ExAgent.Models.Test{}), do: false
  defp stream_text_for(_), do: true

  defp wait_for_human?(state, participant, world) do
    world.phase == :exploration and Participants.ai_pc?(state, participant) and
      Enum.any?(state.participants, fn {n, _} ->
        # An unconscious human cannot answer: companions must not wait on them.
        n != participant and Participants.human?(state, n) and
          match?(%{hp: hp} when is_integer(hp) and hp > 0, world.characters[n])
      end)
  end

  # What the DM must not narrate again: the consequences published since its
  # own last beat, and that beat itself (r10: ~15 of 32 consequences and some
  # DM beats came back almost word for word on the next DM turn).
  @doc false
  def dm_echo_sources("dm", turn_id, events) when is_list(events) do
    events
    |> Enum.reverse()
    |> Enum.take(60)
    |> Enum.filter(
      &(&1.type == :narration and &1.actor == "dm" and &1.payload["turn_id"] != turn_id)
    )
    |> Enum.reduce_while([], fn e, acc ->
      text = e.payload["text"]

      cond do
        not is_binary(text) or text == "" -> {:cont, acc}
        e.payload["kind"] in ["consequence", :consequence] -> {:cont, [text | acc]}
        e.payload["kind"] in ["opening", :opening] -> {:halt, acc}
        true -> {:halt, [text | acc]}
      end
    end)
  end

  def dm_echo_sources(_participant, _turn_id, _events), do: []
end
