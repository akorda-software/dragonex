defmodule Dragonex.Game do
  @moduledoc """
  The process that owns one partida's turn loop — the application layer above the
  `ExAgent.Session` motor.

  The Game is the **single source of durability**: before acknowledging a rule
  tool and after every beat it persists
  the live `Dragonex.World` (jsonb via Codec), the turn position and an appended
  event to Postgres. The `ExAgent.Session` runs in-memory as the engine; if the
  Game process dies, a fresh one rehydrates the same `game_id` from Postgres and
  resumes exactly where it left off.

  ## The loop

  Micro-machine **actor → turnmaster → handoff**:

    * **TurnMaster beat** — cheap agent decides who acts next (`give_turn_to`,
      `cut_in`, `react`, `pass_to_dm`, `end_scene`). Tools only **record** the
      decision; this GenServer applies it via `Session.handoff/2` /
      `Session.update_state/3` (single-writer). On failure → `WorldDriven`
      fallback.
    * **AI actor turn** (DM or AI PC) → agent beat in a **Task**. On success,
      do **not** `end_turn`; hand the floor to TurnMaster.
    * **Human turn** → `:waiting` until `declare/3`; then the same actor→TM pair.

  `controlled_by?` still enforces that only the current actor uses resolution
  tools. `WorldDriven` remains the Session policy and the safety net.

  ## Collaborators (extracted modules)

  All of them run **inside this GenServer's process** (single-writer):

    * `Dragonex.Game.Bootstrap`    — rehydrates the engine + agents from Postgres.
    * `Dragonex.Game.Beats`        — launches actor/TurnMaster beats as Tasks.
    * `Dragonex.Game.Settlement`   — settles beat results (success, fallbacks, retries).
    * `Dragonex.Game.Turnmaster`   — applies TM decisions + WorldDriven fallback.
    * `Dragonex.Game.Combat`       — engine-driven combat/round bookkeeping.
    * `Dragonex.Game.Persistence`  — Postgres snapshots + PubSub broadcasts.
    * `Dragonex.Game.Participants` — roster predicates (human? / ai_pc? / …).

  ## Restart / rehydrate

  On `init`, the Game loads its row from Postgres, decodes the world, rebuilds
  the Session, and `handoff`s to the stored `current_participant`. Fresh games
  open on the TurnMaster phase; resumed games open on `:actor`.
  """

  use GenServer
  require Logger

  alias Dragonex.Game.SessionState
  alias Dragonex.{Games, Heroes.Progression, Intents, World}

  alias Dragonex.Game.{
    Beat,
    Bootstrap,
    Beats,
    ManualDice,
    Participants,
    Persistence,
    PendingRetry,
    Settlement,
    Turnmaster
  }

  alias Dragonex.Game.Guardrails
  alias Dragonex.Game.Instructions
  alias Dragonex.Game.StableRecovery
  alias ExAgent.Session

  @tick :advance

  # How many events the snapshot ships by default for the chat timeline. Older
  # events are paged in on demand by the LiveView. A partida of moderate length
  # produces ~10-30 events per round (turn marker + 1-2 declarations + dice +
  # narration per beat) — 200 covers most sessions without a reload.
  @chat_window 200

  defstruct game_id: nil,
            game: nil,
            session: nil,
            dm: nil,
            # TurnMaster agent server — decides who acts next.
            turnmaster: nil,
            # Ordinary combat follows initiative without a model request.
            # :turnmaster retains consultation for deterministic diagnostics.
            combat_handoffs: :initiative,
            pc_agents: %{},
            model: nil,
            summarizer: nil,
            scene_model: nil,
            roller: nil,
            participants: %{},
            # Pending declared intents: %{participant_name => text}. A human can
            # declare an action anytime; the loop consumes it on their turn.
            intents: %{},
            status: :configuring,
            busy: nil,
            # Consecutive beats that ended in the soft fallback. Reset to 0 on
            # any successful beat. Reaching @max_fallback_streak pauses the loop.
            fallback_streak: 0,
            # Micro-machine phase of the actor→turnmaster pair.
            # :actor runs DM/PC; :turnmaster runs the handoff agent.
            loop_phase: :turnmaster,
            # Who just finished an actor beat (fed into the TurnMaster brief).
            last_actor: nil,
            # Whether the last actor beat was a mini-turn (cut_in/react).
            last_was_mini: false,
            # Actor interrupted by cut_in/react — brief nudges TM to return.
            interrupted: nil,
            # Anti-loop: consecutive give_turn_to of the same actor.
            tm_same_actor_streak: 0,
            # Circuit breaker for hard TurnMaster failures.
            tm_fallback_streak: 0,
            # Optional nudge stitched into the next TM instruction.
            tm_nudge: nil,
            # Next actor beat is a mini-turn (cut_in/react) — do not mark
            # acted_this_round when it settles.
            pending_mini: false,
            # Signature of the intents map that last triggered a TM re-eval
            # while parked on another human (anti-spam: same text → no-op).
            tm_intent_sig: nil,
            # True while the current TM beat was kicked off by an off-turn
            # declare during :waiting. Fallback must NOT steal the waiter's
            # floor (WorldDriven end_turn would skip them).
            tm_reeval: false,
            # Stable human PC the DM was already told to wake by advancing the
            # clock. If the next DM turn still finds them unconscious, the
            # engine moves the clock itself (r6 tavern: ~180 frozen events).
            stable_nudged: nil,
            # DM turns in a row with the party worn and nothing hostile in
            # sight (r16 F: 19 turns, 0 rests); escalates the respite note.
            worn_streak: 0,
            # Exploration stall: hash of what the table can change (facts,
            # clock, who is present, PC hp/inventory/conditions) at the last
            # DM turn, and how many DM turns in a row it stayed the same.
            stall_sig: nil,
            stall_streak: 0,
            # Signature when a forced advance fired. If the next DM turn finds
            # the same world, the advance was an omen: fire it once more
            # (r11 C-3: two of six advances were answered with presagios).
            advance_sig: nil,
            advance_retry: false,
            # Runtime-only manual dice (cubilete) registrations and in-flight
            # requests. Never persisted to World/Codec: browser tabs are ephemeral.
            manual_rollers: %{},
            pending_manual_rolls: %{},
            manual_roll_timeout_ms: 45_000

  # --------------------------------------------------------------- API

  @doc """
  Start a Game process for `game_id`, rehydrating from Postgres. Options:

    * `:model`  — the LLM model for the DM agent (defaults to env/provider config in `Dragonex.Models`).
    * `:roller` — a `(sides -> value)` dice fn (defaults to `Dragonex.Dice.roll`).
    * `:combat_handoffs` — `:initiative` (default) or `:turnmaster` for consultation tests.
  """
  @spec start_link({term(), keyword()}) :: GenServer.on_start()
  def start_link({game_id, opts}),
    do:
      GenServer.start_link(__MODULE__, {game_id, opts},
        name: Dragonex.Game.Supervisor.via(game_id)
      )

  # :transient so a crash restarts (rehydrating from DB) but a clean
  # `stop_game/1` (:normal) does not — the partida is paused in Postgres.
  def child_spec({game_id, opts}) do
    %{
      id: {__MODULE__, game_id},
      start: {__MODULE__, :start_link, [{game_id, opts}]},
      restart: :transient
    }
  end

  @doc "Ensure a Game process is running for `game_id` (starts one if absent)."
  @spec ensure_started(term(), keyword()) :: {:ok, pid()} | {:error, term()}
  def ensure_started(game_id, opts \\ []) do
    case Dragonex.Game.Supervisor.whereis(game_id) do
      nil -> Dragonex.Game.Supervisor.start_game(game_id, opts)
      pid -> {:ok, pid}
    end
  end

  @doc """
  Restart the Game process for `game_id` (stop + rehydrate from Postgres).

  Used by the Ajustes modal to apply a provider/model/thinking change: the model
  is baked into the DM agent at start, so a config change needs a fresh process
  to pick it up. The partida's world + turn position are persisted, so it
  resumes at the same point with the new model wired in. Any in-flight beat is
  discarded. Acknowledged rule effects are retained; pending narration is not
  required to finish before those effects are saved.
  """
  @spec restart(term(), keyword()) :: {:ok, pid()} | {:error, term()}
  def restart(game_id, opts \\ []) do
    Dragonex.Game.KeyRevocation.restart(game_id, opts, &restart_with_models(game_id, &1))
  end

  defp restart_with_models(game_id, opts) do
    {ai, opts} = Keyword.pop(opts, :ai)
    _ = Dragonex.Game.Supervisor.stop_game(game_id)

    # terminate_child is synchronous, but the Registry drops the key
    # asynchronously on the process :DOWN. If we start immediately, ensure_started
    # can see the stale (dead) pid and skip starting a fresh Game — leaving no
    # live process and the LiveView stuck on "Cargando partida…". Poll briefly
    # until the key is gone, then start a brand new process.
    wait_until_gone(game_id)

    # A new table AI is saved with no Game alive, so nothing else writes
    # the row meanwhile; a failed start puts the previous choice back.
    previous = if ai, do: Dragonex.Games.get_game(game_id).ai
    if ai, do: :ok = Dragonex.Games.set_ai(game_id, ai)

    case Dragonex.Game.Supervisor.start_game(game_id, opts) do
      {:ok, pid} ->
        {:ok, pid}

      {:error, {:already_started, pid}} ->
        {:ok, pid}

      other ->
        if ai, do: :ok = Dragonex.Games.set_ai(game_id, previous || %{})
        other
    end
  end

  defp wait_until_gone(game_id), do: wait_until_gone(game_id, 100)
  defp wait_until_gone(_game_id, 0), do: :ok

  defp wait_until_gone(game_id, n) do
    case {Dragonex.Game.Supervisor.whereis(game_id),
          Dragonex.Game.TableSupervisor.whereis(game_id)} do
      {nil, nil} ->
        :ok

      _ ->
        Process.sleep(5)
        wait_until_gone(game_id, n - 1)
    end
  end

  @doc "The participant whose turn it is."
  @spec current(GenServer.server()) :: term() | nil
  def current(server), do: GenServer.call(server, :current)

  @doc "The live world (struct)."
  @spec world(GenServer.server()) :: Dragonex.World.t()
  def world(server), do: GenServer.call(server, :world)

  @doc "The Game process status (`:running | :waiting | :paused | :ended`)."
  @spec status(GenServer.server()) :: atom()
  def status(server), do: GenServer.call(server, :status)

  @doc "A snapshot for rendering, with a bounded recent history window (default 200 events)."
  @spec snapshot(GenServer.server(), pos_integer()) :: map()
  def snapshot(server, event_limit \\ @chat_window)
      when is_integer(event_limit) and event_limit > 0,
      do: GenServer.call(server, {:snapshot, min(event_limit, 2_000)})

  @doc """
  Sincroniza una subida de nivel del héroe al `Character` vivo de la partida,
  **dentro del GenServer** (respeta el single-writer): aplica el merge al `World`
  del Session, actualiza el snapshot `characters.sheet`, persiste y avisa por
  PubSub. Es la vía correcta desde el LiveView de level-up cuando la partida
  está corriendo (evita que el siguiente `persist` pise el cambio).
  """
  @spec sync_hero_level_up(GenServer.server(), term(), Dragonex.Character.t()) ::
          :ok | {:error, :not_found | :stale_level | :sync_failed}
  def sync_hero_level_up(server, hero_id, %Dragonex.Character{} = new_sheet) do
    GenServer.call(server, {:sync_hero_level_up, hero_id, new_sheet})
  end

  @doc "Advance the user's unlinked human PC one earned level, once for the displayed level."
  @spec level_up_preset(GenServer.server(), Dragonex.Accounts.User.t(), String.t(), pos_integer()) ::
          :ok | {:error, term()}
  def level_up_preset(server, user, viewer, expected_level) do
    GenServer.call(server, {:level_up_preset, user, viewer, expected_level})
  end

  @doc """
  A human **declares** an action as `participant` — anytime, even off-turn.

  The intent is recorded (so the partida keeps its plan across a restart). If it
  happens to be that participant's turn right now (and nothing is in flight), the
  Game resolves it immediately; otherwise it is queued and the loop resolves it
  when the turn arrives. The DM then *values* it on resolution — a valid action
  resolves through the tools; an impossible/contradictory one is narrated away or
  ignored by the engine's control guard.
  """
  @spec declare(GenServer.server(), term(), String.t()) ::
          {:ok, :resolving | :queued} | {:error, term()}
  def declare(_server, _participant, text) when not is_binary(text) or byte_size(text) > 4096,
    do: {:error, :invalid_text}

  def declare(server, participant, text),
    do: GenServer.call(server, {:declare, participant, text})

  @doc "Clear a participant's pending intent (e.g. they changed their mind)."
  @spec clear_intent(GenServer.server(), term()) :: :ok
  def clear_intent(server, participant), do: GenServer.call(server, {:clear_intent, participant})

  @doc "Pause the loop (the current state is persisted). AI beats stop auto-running."
  @spec pause(GenServer.server()) :: :ok | {:error, term()}
  def pause(server), do: GenServer.call(server, :pause)

  @doc "Resume a paused partida; if it's an AI turn, the beat auto-runs."
  @spec resume(GenServer.server()) :: :ok | {:error, term()}
  def resume(server), do: GenServer.call(server, :resume)

  @doc "Enable AI auto-play for a human participant (creates a PCAgent for them)."
  @spec enable_auto_play(GenServer.server(), String.t()) :: :ok | {:error, term()}
  def enable_auto_play(server, participant),
    do: GenServer.call(server, {:set_auto_play, participant, true})

  @doc "Disable AI auto-play for a participant (returns them to manual control)."
  @spec disable_auto_play(GenServer.server(), String.t()) :: :ok | {:error, term()}
  def disable_auto_play(server, participant),
    do: GenServer.call(server, {:set_auto_play, participant, false})

  @doc """
  Register (or unregister) the calling LiveView process as the interactive
  manual-dice roller (cubilete) for `participant`.
  """
  @spec register_manual_dice(GenServer.server(), String.t(), boolean(), String.t()) :: :ok
  def register_manual_dice(server, participant, enabled?, engine \\ "2d") do
    GenServer.call(server, {:register_manual_dice, participant, enabled?, engine})
  end

  @doc "Submit the landed dice values (or `:settled` for 2D) for a pending manual roll."
  @spec submit_manual_roll(GenServer.server(), String.t(), [pos_integer()] | :settled) ::
          :ok | {:error, :stale}
  def submit_manual_roll(server, request_id, values) when is_binary(request_id) do
    GenServer.call(server, {:submit_manual_roll, request_id, values})
  end

  @doc "Cancel a pending manual roll and fall back immediately to server RNG."
  @spec cancel_manual_roll(GenServer.server(), String.t()) :: :ok
  def cancel_manual_roll(server, request_id) when is_binary(request_id) do
    GenServer.call(server, {:cancel_manual_roll, request_id})
  end

  @doc false
  def request_manual_roll(server, who, kind, reason, dice_sides)
      when is_binary(who) and is_list(dice_sides) do
    GenServer.call(server, {:request_manual_roll, who, kind, reason, dice_sides}, 65_000)
  catch
    :exit, _ -> :auto
  end

  @doc """
  Test/debug helper: block until `predicate.(snapshot)` is truthy (or times out).
  `snapshot/1` returns `%{world, current, status, round}`. Safer than
  `await_turn/3` for AI participants, which the loop auto-advances past quickly.
  """
  @spec await(GenServer.server(), (map() -> boolean()), non_neg_integer()) :: :ok | :timeout
  def await(server, predicate, timeout_ms \\ 5_000) do
    deadline = System.monotonic_time(:millisecond) + timeout_ms

    Stream.repeatedly(fn ->
      if predicate.(snapshot(server)), do: :done, else: :wait
    end)
    |> Enum.find_value(fn
      :done ->
        :ok

      :wait ->
        if System.monotonic_time(:millisecond) >= deadline,
          do: :timeout,
          else:
            (
              Process.sleep(10)
              nil
            )
    end)
  end

  @doc """
  Test/debug helper: block until `Session.current` equals `participant` (or
  times out). Lets a test follow an async AI beat to its completion.
  """
  @spec await_turn(GenServer.server(), term(), non_neg_integer()) :: :ok | :timeout
  def await_turn(server, participant, timeout_ms \\ 5_000) do
    deadline = System.monotonic_time(:millisecond) + timeout_ms

    Stream.repeatedly(fn ->
      if current(server) == participant, do: :done, else: :wait
    end)
    |> Enum.find_value(fn
      :done ->
        :ok

      :wait ->
        if System.monotonic_time(:millisecond) >= deadline,
          do: :timeout,
          else:
            (
              Process.sleep(10)
              nil
            )
    end)
  end

  # --------------------------------------------------------------- init

  @impl true
  def init({game_id, opts}) do
    # Let OTP process supervisor shutdown after the current callback replies,
    # instead of interrupting an in-progress SQL operation.
    Process.flag(:trap_exit, true)

    case Games.get_game(game_id) do
      nil ->
        {:stop, {:not_found, game_id}}

      %Games.Game{} = game ->
        # Every message this table produces follows its language.
        Dragonex.I18n.put_locale(game.locale)
        state = Bootstrap.rehydrate(game_id, game, opts)
        send(self(), @tick)
        {:ok, state}
    end
  end

  # --------------------------------------------------------------- calls

  @doc "Apply and save a live actor tool's world change before acknowledging it."
  def commit_rule_change(server, deps, change) when is_function(change, 1),
    do: GenServer.call(server, {:commit_rule_change, deps, change})

  @impl true
  def handle_call({:credential_changed, user_id, provider, action}, _from, state) do
    {reply, state} = Dragonex.Game.KeyRevocation.transition(state, user_id, provider, action)
    {:reply, reply, state}
  end

  def handle_call({:tool_replay, deps, key}, _from, state) do
    {reply, state} = Dragonex.Game.ToolReplay.lookup(state, deps, key)
    {:reply, reply, state}
  end

  def handle_call({:remember_tool_result, deps, key, result}, _from, state) do
    {reply, state} = Dragonex.Game.ToolReplay.remember(state, deps, key, result)
    {:reply, reply, state}
  end

  def handle_call({:commit_rule_change, deps, change}, _from, state) do
    {reply, state} = Dragonex.Game.RuleCheckpoint.commit(state, deps, change)
    {:reply, reply, state}
  end

  # A provider retry can cross a run boundary. The beat owns its correction
  # slots (`Beat.narration_budget/0`), and a paused or replaced beat cannot
  # start another call.
  def handle_call(
        {:narration_correction, turn_id, owner},
        _from,
        %{
          status: :running,
          busy: %Beat{turn_id: turn_id, pid: owner, narration_retries: spent} = beat
        } = state
      ) do
    if spent < Beat.narration_budget(),
      do: {:reply, :ok, %{state | busy: %{beat | narration_retries: spent + 1}}},
      else: {:reply, :closed, state}
  end

  def handle_call({:narration_correction, _, _}, _from, state), do: {:reply, :closed, state}

  def handle_call({:publish_narration, deps, raw, complete}, _from, state) do
    {reply, state} = Dragonex.Game.NarrationCheckpoint.commit(state, deps, raw, complete)
    {:reply, reply, state}
  end

  def handle_call(:current, _from, state),
    do: {:reply, SessionState.current!(state.session), state}

  def handle_call(:world, _from, state),
    do: {:reply, SessionState.world!(state.session), state}

  def handle_call(:status, _from, state), do: {:reply, state.status, state}

  def handle_call(:snapshot, from, state),
    do: handle_call({:snapshot, @chat_window}, from, state)

  def handle_call({:snapshot, event_limit}, _from, state) do
    world = SessionState.world!(state.session)

    snap = %{
      game_id: state.game_id,
      world: world,
      current: SessionState.current!(state.session),
      status: state.status,
      busy_stage: snapshot_busy_stage(state),
      round: world.round,
      # The roster {name => kind} so a viewer can claim a human participant.
      participants: state.participants,
      intents: Intents.display(state.intents),
      # Human participants currently auto-played by an agent (so the toggle
      # reflects real engine state across reloads / multiple tabs).
      auto: Participants.auto_humans(state),
      # The chat timeline: recent visible events, oldest-first. Bundled here so
      # the LiveView renders purely from the snapshot (no direct Repo access).
      # The LiveView expands its retained window when paging upward. Reading
      # that whole window on updates also removes narrations deleted by retry.
      events: Games.recent_events(state.game_id, event_limit),
      # Whether older events exist beyond the loaded window — drives the
      # "cargar más" button at the top of the log.
      has_more_events: Games.count_events(state.game_id) > event_limit
    }

    {:reply, snap, state}
  end

  def handle_call({:declare, participant, text}, _from, state) do
    text = String.trim(text)
    current = SessionState.current!(state.session)

    cond do
      # Only a human participant can declare (not the DM / monsters).
      not Participants.human?(state, participant) ->
        {:reply, {:error, :not_your_turn}, state}

      text == "" ->
        # Empty declare clears any prior intent.
        intents = Map.delete(state.intents, participant)
        Games.save_intents(state.game_id, intents)
        {:reply, {:ok, :queued}, %{state | intents: intents}}

      true ->
        # Record the intent (durable) so it survives a restart / off-turn wait.
        world = SessionState.world!(state.session)
        intents = Intents.put(state.intents, participant, text, world.phase)
        Games.save_intents(state.game_id, intents)
        state = %{state | intents: intents}

        # Resolve immediately if it's this participant's turn and idle.
        can_resolve_now? =
          state.status == :waiting and state.busy == nil and current == participant

        if can_resolve_now? do
          # Live resolution: append the :turn marker first so the consumed
          # intent and the ensuing beat share the same turn_id (matches the
          # loop path through advance/1).
          turn_id = Beats.generate_turn_id()
          world = SessionState.world!(state.session)
          Beats.append_turn_marker(state.game_id, participant, turn_id, world)
          state = Beats.consume_intent(state, participant, turn_id, world)
          Persistence.broadcast_updated(state)
          {:reply, {:ok, :resolving}, state}
        else
          state = maybe_reeval_turnmaster(state, participant)
          Persistence.broadcast_updated(state)
          {:reply, {:ok, :queued}, state}
        end
    end
  end

  def handle_call({:clear_intent, participant}, _from, state) do
    intents = Map.delete(state.intents, participant)
    Games.save_intents(state.game_id, intents)
    Persistence.broadcast_updated(%{state | intents: intents})
    {:reply, :ok, %{state | intents: intents}}
  end

  def handle_call({:register_manual_dice, participant, enabled?, engine}, {pid, _tag}, state) do
    {:reply, :ok, ManualDice.register(state, participant, enabled?, engine, pid)}
  end

  def handle_call({:request_manual_roll, who, kind, reason, dice_sides}, from, state) do
    ManualDice.request(state, from, who, kind, reason, dice_sides)
  end

  def handle_call({:submit_manual_roll, request_id, values}, {pid, _tag}, state) do
    ManualDice.submit(state, request_id, values, pid)
  end

  def handle_call({:cancel_manual_roll, request_id}, {pid, _tag}, state) do
    ManualDice.cancel(state, request_id, pid)
  end

  def handle_call(:pause, _from, %{status: status} = state) when status in [:running, :waiting] do
    state = ManualDice.cancel_all(state)
    {:ok, _} = Games.set_status(state.game_id, :paused)
    Persistence.broadcast_updated(state)
    {:reply, :ok, %{state | status: :paused}}
  end

  def handle_call(:pause, _from, state),
    do: {:reply, {:error, {:not_running, state.status}}, state}

  def handle_call(:resume, _from, %{status: :paused} = state) do
    case Dragonex.Game.Combat.recover_hostile_initiative(state) do
      {:ok, state} ->
        {:ok, _} = Games.set_status(state.game_id, :running)
        state = %{state | status: :running}
        Persistence.broadcast_updated(state)
        send(self(), @tick)
        {:reply, :ok, state}

      {:error, reason, paused} ->
        {:reply, {:error, reason}, paused}
    end
  end

  def handle_call(:resume, _from, state),
    do: {:reply, {:error, {:not_paused, state.status}}, state}

  def handle_call({:set_auto_play, participant, true}, _from, state) do
    cond do
      # Already has an agent (original AI or already auto-playing)
      Map.has_key?(state.pc_agents, participant) ->
        {:reply, :ok, state}

      # Human participant → create an agent for them
      Participants.human?(state, participant) ->
        character = Participants.world_character(state, participant)

        if character do
          {_name, pid} =
            Bootstrap.start_pc_agent(
              state.game,
              state.model,
              state.summarizer || Dragonex.Models.summarizer(),
              participant,
              character,
              "auto-#{participant}"
            )

          state =
            state
            |> Map.put(:pc_agents, Map.put(state.pc_agents, participant, pid))
            |> ManualDice.cancel_for_participant(participant)

          # If we're auto-enabling on the human's OWN waiting turn, the loop is
          # parked in :waiting and advance() no-ops on non-:running status — the
          # tick would do nothing and the game wedges. Flip to :running so the
          # PCAgent actually plays this turn (mirrors consume_intent).
          state =
            if state.status == :waiting and SessionState.current!(state.session) == participant do
              %{state | status: :running}
            else
              state
            end

          send(self(), @tick)
          Persistence.broadcast_updated(state)
          {:reply, :ok, state}
        else
          {:reply, {:error, :not_found}, state}
        end

      true ->
        {:reply, {:error, :not_human}, state}
    end
  end

  def handle_call({:set_auto_play, participant, false}, _from, state) do
    # Only remove agents for human participants (auto-play agents).
    # Original AI PC agents are kept (they were created in rehydrate).
    if Participants.human?(state, participant) do
      case Map.get(state.pc_agents, participant) do
        pid when is_pid(pid) -> GenServer.stop(pid)
        _ -> :ok
      end

      state = %{state | pc_agents: Map.delete(state.pc_agents, participant)}
      Persistence.broadcast_updated(state)
      {:reply, :ok, state}
    else
      {:reply, :ok, state}
    end
  end

  def handle_call({:level_up_preset, user, viewer, expected_level}, _from, state) do
    world = SessionState.world!(state.session)

    result =
      with %{name: ^viewer, hero_id: nil} <-
             Games.player_character(Games.get_game(state.game_id), user),
           %{side: "pc", level: level, xp: xp} <- World.character(world, viewer) do
        cond do
          level != expected_level ->
            {:error, :stale_level}

          not Progression.can_level_up?(level, xp || 0) ->
            {:error, :insufficient_xp}

          true ->
            with {:ok, candidate} <- World.level_up(viewer).(world) do
              commit_level_up(state, viewer, candidate, nil)
            end
        end
      else
        _ -> {:error, :forbidden}
      end

    {:reply, result, state}
  end

  def handle_call({:sync_hero_level_up, hero_id, %Dragonex.Character{} = new_sheet}, _from, state) do
    game = Games.get_game(state.game_id)
    world = SessionState.world!(state.session)

    result =
      with true <- is_integer(hero_id) and not is_nil(game),
           %{name: name} <- Enum.find(game.characters, &(&1.hero_id == hero_id)),
           %{level: level} <- World.character(world, name) do
        if new_sheet.level < level do
          {:error, :stale_level}
        else
          candidate = Games.merge_character_level_up(world, name, new_sheet)
          commit_level_up(state, name, candidate, {hero_id, new_sheet})
        end
      else
        _ -> {:error, :not_found}
      end

    {:reply, result, state}
  end

  # A level-up neither takes the floor nor consumes the acting character's turn.
  defp commit_level_up(state, name, candidate, library_sheet) do
    actor = SessionState.current!(state.session) || name

    with {:ok, :ok} <- Persistence.persist_level_up(state, candidate, library_sheet),
         {:ok, _} <- Session.update_state(state.session, actor, fn _ -> {:ok, candidate} end) do
      Persistence.broadcast_updated(state)
      :ok
    end
  end

  # --------------------------------------------------------------- loop

  @impl true
  def handle_info(@tick, state) do
    {:noreply, advance(state)}
  rescue
    # A deleted game (its row removed while the GenServer kept running) surfaces
    # as a foreign_key_constraint violation when we try to append events. Without
    # this guard the process crashes on every tick and the :transient supervisor
    # restarts it in an infinite loop, flooding the log. Stop cleanly instead —
    # the partida is gone, there is nothing more to do.
    e in Ecto.ConstraintError ->
      Logger.warning(
        "dragonex game #{state.game_id} stopping: its row is gone (#{Exception.message(e)})"
      )

      {:stop, :normal, state}
  catch
    :throw, {:combat_end_commit_failed, paused} ->
      {:noreply, paused}
  end

  # The narrator finished and its current Task is starting read-only scene
  # review. Old tasks/turns and repeated stage notifications are ignored.
  def handle_info(
        {:scene_review_started, pid, turn_id},
        %{
          busy: %Beat{pid: pid, turn_id: turn_id, participant: "dm", kind: :actor, stage: :acting}
        } = state
      )
      when is_pid(pid) and is_binary(turn_id) do
    state = %{state | busy: %{state.busy | stage: :scene_review}}
    Persistence.broadcast_updated(state)
    {:noreply, state}
  end

  # A beat Task finished successfully. Match real Task monitor refs so this
  # clause does not shadow the atom-tagged retry messages below.
  def handle_info({ref, result}, %{busy: busy} = state) when is_reference(ref) do
    cond do
      match?(%Beat{ref: ^ref}, busy) ->
        Process.demonitor(ref, [:flush])
        {:noreply, Settlement.handle_beat_result(state, result)}

      true ->
        # Stale result from a beat no longer tracked (e.g. after a restart) — drop it.
        {:noreply, state}
    end
  end

  # A beat Task crashed.
  def handle_info({:DOWN, ref, :process, _pid, reason}, %{busy: %Beat{ref: ref}} = state) do
    Process.demonitor(ref, [:flush])

    Logger.warning(
      "dragonex game #{state.game_id} beat crashed during turn #{state.busy.turn_id}"
    )

    {:noreply, Settlement.handle_beat_result(state, {:error, {:crashed, reason}})}
  end

  # A monitored LiveView disconnected — unregister its manual dice cubilete and
  # resolve any pending manual roll immediately with server RNG.
  def handle_info({:DOWN, ref, :process, pid, _reason}, state) do
    {_tag, state} = ManualDice.handle_down(state, ref, pid)
    {:noreply, state}
  end

  def handle_info({:manual_roll_timeout, request_id}, state) do
    {:noreply, ManualDice.timeout(state, request_id)}
  end

  # The backoff window for a transient-provider retry elapsed — relaunch the
  # beat. While we were sleeping, `busy` was kept as a `pending_retry` marker
  # (no Task ref) so `advance/1` did NOT kick a competing beat and the turn
  # position stayed put. If the user paused during the window, re-arm the timer
  # and wait for resume rather than firing a beat under a paused loop.
  def handle_info({:retry_beat, turn_id}, %{busy: %PendingRetry{turn_id: turn_id}} = state) do
    if state.status != :running do
      Process.send_after(self(), {:retry_beat, turn_id}, 500)
      {:noreply, state}
    else
      %PendingRetry{
        participant: participant,
        instruction: instruction,
        transient_retries: tr,
        max_token_retries: mr
      } = state.busy

      world = SessionState.world!(state.session)

      retries = %{
        transient_retries: tr,
        max_token_retries: mr,
        model_retry: state.busy.model_retry,
        mini_turn: state.busy.mini_turn,
        death_save_required: state.busy.death_save_required,
        inventory_resolution: state.busy.inventory_resolution,
        narration_retries: state.busy.narration_retries,
        tool_results: state.busy.tool_results
      }

      state = %{state | busy: nil, status: :running}

      state =
        if participant == "turnmaster" do
          Beats.run_turnmaster_beat(state, turn_id, world, retries)
        else
          Beats.run_beat(state, participant, instruction, turn_id, world, retries)
        end

      {:noreply, state}
    end
  end

  def handle_info({:EXIT, pid, _reason}, state) do
    if pid in [state.session, state.dm, state.turnmaster | Map.values(state.pc_agents)] do
      Logger.warning("dragonex game #{state.game_id} restarting after an auxiliary stopped")
      {:stop, :game_child_down, state}
    else
      # An autoplay server intentionally removed from pc_agents has already
      # stopped normally. Its queued EXIT must not restart the whole game.
      {:noreply, state}
    end
  end

  def handle_info({:credential_transition_failed, id}, %{game_id: id} = state),
    do: {:stop, :normal, state}

  def handle_info(_msg, state), do: {:noreply, state}

  @impl true
  def format_status(status) do
    # A supervised auxiliary failure logs this state. Models can contain
    # provider credentials, so expose only operational fields in OTP reports.
    %{status | state: Map.take(status.state, [:game_id, :status, :loop_phase, :last_actor])}
  end

  # The one-step advance: micro-machine actor → turnmaster. Never
  # auto-chains more than one beat per tick (each completed beat schedules the
  # next). WorldDriven remains the Session policy and the fallback when the
  # TurnMaster cannot produce a valid decision.
  defp advance(%{status: status} = state) when status != :running, do: state

  defp advance(%{busy: b} = state) when b != nil, do: state

  defp advance(state) do
    case Dragonex.Game.Combat.recover_hostile_initiative(state) do
      {:ok, state} -> advance_settled(state)
      {:error, _reason, paused} -> paused
    end
  end

  defp advance_settled(state) do
    case Dragonex.Game.Combat.retry_pending_turn(state) do
      {:retried, state} ->
        if state.status == :running, do: send(self(), @tick)
        state

      :none ->
        # A saved last-enemy defeat can precede the phase transition. Finish
        # that transition before waiting/consuming a stale combat declaration.
        # An unfinished actor first needs its receipt and final feedback.
        world = SessionState.world!(state.session)

        state =
          if is_nil(Map.get(world, :actor_checkpoint)),
            do: Dragonex.Game.Combat.maybe_end_combat(state),
            else: state

        advance_ready(state)
    end
  end

  defp advance_ready(%{loop_phase: :turnmaster} = state) do
    world = SessionState.world!(state.session)

    cond do
      (name = Turnmaster.combat_main_handoff(state, world)) != nil ->
        Turnmaster.settle_combat_main_handoff(state, name)

      (name = Turnmaster.exploration_conversation_target(state, world)) != nil ->
        Turnmaster.settle_exploration_conversation(state, name)

      Turnmaster.exploration_opener?(state, world) ->
        Turnmaster.settle_exploration_opener(state)

      # A human's order to a named companion is answered by that companion.
      (name = Turnmaster.exploration_ordered_companion(state, world)) != nil ->
        Turnmaster.settle_exploration_dm_addressed_human(state, name)

      # After the human has held the floor for @companion_after turns, give the
      # longest-silent AI companion a turn even when the DM ended with a question.
      (name = Turnmaster.exploration_companion_due(state, world)) != nil ->
        Turnmaster.settle_exploration_dm_addressed_human(state, name)

      # Fast path: the exploration floor rules would force the TM's
      # decision anyway — settle the handoff without the beat (see
      # `Game.Turnmaster.exploration_dm_addressed_human/2` for the equivalence).
      (name = Turnmaster.exploration_dm_addressed_human(state, world)) != nil ->
        Turnmaster.settle_exploration_dm_addressed_human(state, name)

      (name = Turnmaster.exploration_human_due(state, world)) != nil ->
        Turnmaster.settle_exploration_dm_addressed_human(state, name)

      true ->
        turn_id = Beats.generate_turn_id()
        state = Beats.run_turnmaster_beat(state, turn_id, world)
        %{state | status: :running}
    end
  end

  defp advance_ready(state) do
    case Dragonex.Game.Conversations.prepare_actor(state) do
      {state, nil} -> advance_actor(state)
      {state, name} -> Turnmaster.settle_exploration_conversation(state, name)
    end
  end

  defp advance_actor(state) do
    case SessionState.current!(state.session) do
      nil ->
        Persistence.persist(state, :ended)
        %{state | status: :ended}

      current ->
        # Defer the :turn marker until we KNOW we're going to act. A human who's
        # waiting for input doesn't get a marker yet — it lands when they
        # declare (their path) or when their queued intent is consumed (loop
        # path), so we never emit two markers for one turn.
        world = SessionState.world!(state.session)

        cond do
          # The whole party died and the DM already told the epilogue.
          Dragonex.World.party_dead?(world) and
              Guardrails.epilogue_told?(Games.recent_events(state.game_id, 40)) ->
            {:ok, _} =
              Games.append_event(state.game_id, :system, "system", "all", %{
                kind: "game_over",
                note: Instructions.game_over_note()
              })

            Persistence.persist(state, :ended)
            Persistence.broadcast_updated(%{state | status: :ended})
            %{state | status: :ended}

          # Has an AI agent (original AI PC or auto-play enabled human)
          Participants.ai_pc?(state, current) ->
            # Read before this turn's marker, which answers the order.
            order = Dragonex.Game.CompanionOrders.pending(state, world)
            turn_id = Dragonex.Game.ToolReplay.turn_id(world, current) || Beats.generate_turn_id()
            Beats.append_turn_marker(state.game_id, current, turn_id, world)

            character = Participants.world_character(state, current)

            base =
              Dragonex.PCAgent.instruction(
                current,
                character || Dragonex.Character.new(name: current),
                world
              )

            # Prompts alone couldn't stop a bot from re-declaring the same
            # non-action ("¿subimos al círculo?" x N) every turn. This compares
            # its last two narrations and, when they're near-duplicates, stitches
            # a context-aware nudge onto the instruction. Answering a pending
            # question needs no new action and may repeat confirmed facts.
            context =
              if character && (character.hp || 0) > 0 &&
                   Dragonex.Conversation.response_for(world, current),
                 do: :response,
                 else: :scene

            instruction =
              Guardrails.with_pc_anti_loop(state.game_id, current, base, context: context) <>
                Instructions.companion_order_note(order, current, context == :response)

            state = Beats.run_beat(state, current, instruction, turn_id, world)
            %{state | status: :running}

          Participants.human?(state, current) ->
            checkpoint_turn = Dragonex.Game.ToolReplay.turn_id(world, current)

            declaration =
              if checkpoint_turn,
                do: Games.declaration_for_turn(state.game_id, current, checkpoint_turn)

            if declaration do
              # A manual resolver was interrupted after a durable tool receipt.
              # Finish that original turn before consuming a newly queued intent.
              Beats.run_beat(
                state,
                current,
                Instructions.human_instruction(current, declaration, world.conversation),
                checkpoint_turn,
                world
              )
            else
              case Turnmaster.take_ready_intent(state, current, world) do
                {:ready, state} ->
                  turn_id = Beats.generate_turn_id()
                  Beats.append_turn_marker(state.game_id, current, turn_id, world)
                  state = %{state | status: :running}
                  Beats.consume_intent(state, current, turn_id, world)

                {:none, state} ->
                  Persistence.persist(state, :waiting)
                  Persistence.broadcast_updated(state)
                  %{state | status: :waiting}
              end
            end

          true ->
            # DM's turn (monsters/NPCs).
            replayed_turn = Dragonex.Game.ToolReplay.turn_id(world, current)
            turn_id = replayed_turn || Beats.generate_turn_id()
            Beats.append_turn_marker(state.game_id, current, turn_id, world)

            # A dying PC out of combat still rolls a death save each turn.
            {world, dying_saves} =
              if replayed_turn,
                do: {world, []},
                else: Dragonex.Game.DyingOutOfCombat.roll(state, world, current)

            # Detect stalls where the partida loops without progress:
            #   * post-combate limbo — combate ended but the timeline hasn't
            #     moved past it (PCs re-declare "¿seguimos?" forever).
            #   * exploration limbo — long stretches of pure narration with no
            #     ability check, no spawn, no scene change (the "¿empezamos con
            #     el círculo?" x 10 turns pattern). The DM gets a special
            #     instruction forcing an avance instead of "¿qué hacéis?".
            {state, world, forced_wake} = maybe_force_stable_recovery(state, world, current)
            wait_events = Games.recent_events(state.game_id, 400)
            events = Enum.take(wait_events, -40)

            state =
              track_world_progress(
                state,
                world,
                opening?(wait_events),
                not able_human?(state, world) or declared_since_dm?(wait_events)
              )

            state = track_worn(state, world)

            instruction =
              cond do
                Dragonex.Conversation.world_turn?(world) and
                  world.conversation["world_recipient"] in [nil, ""] and
                    stalled?(state, world) ->
                  {:limbo,
                   Instructions.dm_conversation_stall_instruction(world.conversation) <>
                     Instructions.conversation_own_action_note(events, world.conversation)}

                Dragonex.Conversation.world_turn?(world) ->
                  Instructions.dm_conversation_instruction(world.conversation) <>
                    Instructions.conversation_own_action_note(events, world.conversation)

                Dragonex.Game.WaitResolution.request(current, world, wait_events) != nil ->
                  Instructions.dm_wait_instruction()

                Dragonex.World.party_down?(world) ->
                  Instructions.dm_party_down_instruction(world)

                forced_wake != nil ->
                  forced_wake

                human_stable = human_stable_instruction(world, state) ->
                  human_stable

                Guardrails.post_combat_limbo?(events) ->
                  Instructions.dm_post_combat_instruction(world) <>
                    Instructions.worn_party_note(world, streak: state.worn_streak)

                stalled?(state, world) ->
                  Logger.info(
                    "dragonex game #{state.game_id} exploration limbo — forcing DM avance"
                  )

                  {:limbo,
                   Instructions.dm_advance_instruction(world,
                     question: Guardrails.awaiting_answer?(events, state),
                     no_threat: Instructions.threat_unfair?(events)
                   ) <>
                     Instructions.worn_party_note(world, streak: state.worn_streak)}

                # r10: Lyra 1/7, Vex 1/10 ended their games without anyone
                # offering a rest; the note lived only in the stall branches.
                true ->
                  Instructions.dm_instruction(world.current_combatant) <>
                    Instructions.worn_party_note(world, streak: state.worn_streak)
              end

            # Firing the advance restarts the count: at most one forced advance
            # every Stall.dm_turns() unchanged DM turns (r8: 8 of 31 DM turns).
            {instruction, state} =
              case instruction do
                {:limbo, text} ->
                  retry_note =
                    if state.advance_retry, do: Instructions.dm_advance_retry_note(), else: ""

                  {retry_note <> text, Dragonex.Game.Stall.fired(state)}

                text ->
                  {text, Dragonex.Game.Stall.skipped(state)}
              end

            instruction =
              instruction <>
                Instructions.dying_saves_note(dying_saves) <>
                Instructions.pending_finding_note(
                  events,
                  &Participants.ai_pc?(state, &1),
                  &Participants.human?(state, &1)
                )

            # Bug #4: the DM occasionally narrates a PC acting ("*Lyra ataca al
            # goblin*"). Rule 14 forbids it but prompts alone leak through, so
            # when the DM's LAST narration matches "<pc> <action verb>", this
            # turn's instruction gets a rule-14 reminder stitched on top.
            instruction = Guardrails.with_dm_no_puppet_nudge(events, world, instruction)
            # Anti-repeat: keep DM narration varied (no "se desvanece en humo
            # sulfúrico" x N). Applied after the puppet nudge so both can stack.
            instruction =
              Guardrails.with_dm_anti_repeat(events, instruction,
                world: world,
                context:
                  if(Dragonex.Conversation.world_turn?(world),
                    do: :conversation,
                    else: :scene
                  )
              )

            # Ghost combat v2: if the DM narrated a hostile appearing without
            # spawning it, force a spawn_monster this turn.
            instruction =
              Guardrails.with_dm_unspawned_hostile_nudge(events, world, instruction)

            # Language guard: DeepSeek sometimes drifts into English mid-scene.
            # If the DM's last narration reads English, force Spanish this turn.
            instruction = Guardrails.with_dm_spanish_nudge(events, instruction)

            # A human declaration published without any engine roll must not
            # be narrated by the DM as already resolved.
            instruction = instruction <> Instructions.unresolved_human_intent(events)
            instruction = instruction <> Instructions.travel_note(events, world)
            instruction = instruction <> Instructions.stable_pc_note(world)

            state = Beats.run_beat(state, current, instruction, turn_id, world)
            %{state | status: :running}
        end
    end
  end

  # Off-turn declare while parked on another human: wake the TurnMaster so it
  # can honour the new intent (cut_in / give_turn_to) instead of waiting for
  # the current waiter to speak. Same intent text twice is a no-op (anti-spam).
  # If the TM fails, `fallback_world_driven` sees `tm_reeval` and parks again
  # — it must not WorldDriven-skip the waiter.
  defp maybe_reeval_turnmaster(state, declarer) do
    current = SessionState.current!(state.session)
    sig = intents_sig(state.intents)

    cond do
      state.status != :waiting ->
        state

      state.busy != nil ->
        state

      current == declarer ->
        state

      sig == state.tm_intent_sig ->
        state

      true ->
        send(self(), @tick)

        %{
          state
          | status: :running,
            loop_phase: :turnmaster,
            tm_intent_sig: sig,
            tm_reeval: true
        }
    end
  end

  # Only scalar runtime progress leaves the Game. Paused/waiting tables have
  # no active indicator; the underlying Task may finish normally while paused.
  defp snapshot_busy_stage(%{status: :running, busy: %Beat{kind: :turnmaster}}),
    do: :turnmaster

  defp snapshot_busy_stage(%{status: :running, busy: %Beat{stage: :scene_review}}),
    do: :scene_review

  defp snapshot_busy_stage(%{status: :running, busy: %Beat{}}), do: :acting
  defp snapshot_busy_stage(%{status: :running, busy: %PendingRetry{}}), do: :retrying
  defp snapshot_busy_stage(_), do: nil

  defp intents_sig(intents) when is_map(intents) do
    intents
    |> Enum.map(fn {k, v} -> {to_string(k), Intents.text(v)} end)
    |> Enum.sort()
    |> :erlang.phash2()
  end

  defp intents_sig(_), do: nil

  defp track_world_progress(state, world, opening?, declared?),
    do: Dragonex.Game.Stall.track(state, world_signature(world), opening?, declared?)

  # r12: with two companions each human declaration made 2-3 DM turns, so
  # three unchanged DM turns fired the advance every ~1.5 declarations. Only
  # a DM turn after a declaration counts toward the stall.
  # Tables with no manual player able to declare (all AI, or the human is
  # down) keep counting DM turns.
  defp able_human?(state, world) do
    Enum.any?(Map.keys(state.participants), fn name ->
      Participants.human?(state, name) and not Participants.ai_pc?(state, name) and
        match?(%{hp: hp} when is_integer(hp) and hp > 0, Map.get(world.characters, name))
    end)
  end

  defp declared_since_dm?(events) do
    events
    |> Enum.reverse()
    |> Enum.drop_while(&(&1.type == :turn and &1.actor == "dm"))
    |> Enum.take_while(&(not (&1.type == :turn and &1.actor == "dm")))
    |> Enum.any?(&(&1.type == :action))
  end

  defp opening?(events) do
    not Enum.any?(events, fn e ->
      e.type == :action or
        (e.type == :turn and e.actor not in ["dm", "turnmaster", "system"])
    end)
  end

  defp track_worn(state, world) do
    worn? =
      world.phase == :exploration and not Dragonex.World.has_living_enemies?(world) and
        match?({:worn, _}, Dragonex.Rules.Encounter.party_strain(world))

    %{state | worn_streak: if(worn?, do: Map.get(state, :worn_streak, 0) + 1, else: 0)}
  end

  defp stalled?(state, world), do: Dragonex.Game.Stall.stalled?(state, world.phase)

  defp world_signature(world) do
    present =
      for {name, c} <- Dragonex.World.present_characters(world) do
        {name, c.hp, c.inventory, c.conditions}
      end

    # r10: F followed the tracks north 6 times with 0 set_scene and C never
    # left the stairs; a deliberate set_scene is a move. The reviewer's
    # rewording (refresh_scene) is logged apart and does not count.
    :erlang.phash2(
      {distinct_facts(world.facts), world.elapsed_seconds, Enum.sort(present),
       Dragonex.World.last_set_scene(world)}
    )
  end

  # r13 B: «Vex scouted the rampart and saw the second orc column…» restated
  # the previous fact and counted as progress, so the AVANCE never came back.
  # A fact whose content words mostly repeat an earlier one is not new.
  @doc false
  def distinct_facts(facts) when is_list(facts) do
    facts
    |> Enum.reduce([], fn fact, kept ->
      words = fact_words(fact)

      if Enum.any?(kept, fn {_, seen} -> jaccard(words, seen) >= 0.6 end),
        do: kept,
        else: [{fact, words} | kept]
    end)
    |> Enum.reverse()
    |> Enum.map(&elem(&1, 0))
  end

  def distinct_facts(facts), do: facts

  defp fact_words(fact) do
    fact
    |> to_string()
    |> String.downcase()
    |> String.split(~r/[^\p{L}\p{N}]+/u, trim: true)
    |> Enum.filter(&(String.length(&1) >= 4))
    |> MapSet.new()
  end

  defp jaccard(a, b) do
    union = MapSet.size(MapSet.union(a, b))
    if union == 0, do: 1.0, else: MapSet.size(MapSet.intersection(a, b)) / union
  end

  # The DM ignored the advance order for a stable PC (see StableRecovery):
  # the engine moves the clock to the recovery itself and the DM only
  # narrates the awakening.
  defp maybe_force_stable_recovery(state, world, actor) do
    who =
      cond do
        human_stable_instruction(world, state) -> :human
        Instructions.stable_pc_note(world) != "" -> :companion
        true -> nil
      end

    case StableRecovery.step(state.stable_nudged, who, Dragonex.World.next_recovery(world)) do
      {:force, name, seconds} -> force_stable_recovery(state, world, actor, name, seconds)
      {:wait, nudged} -> {%{state | stable_nudged: nudged}, world, nil}
      :clear -> {%{state | stable_nudged: nil}, world, nil}
    end
  end

  defp force_stable_recovery(state, world, actor, name, seconds) do
    case Session.update_state(state.session, actor, Dragonex.World.advance_time(seconds)) do
      {:ok, _} ->
        {:ok, _} =
          Games.append_event(state.game_id, :system, "system", "all", %{
            kind: "time_advanced",
            woke: name,
            note: Instructions.forced_recovery_note(name, seconds)
          })

        {%{state | stable_nudged: nil}, SessionState.world!(state.session),
         Instructions.dm_forced_wake_instruction(name, seconds)}

      {:error, reason} ->
        Logger.warning(
          "dragonex game #{state.game_id}: no se pudo avanzar el reloj para #{name}: " <>
            inspect(reason)
        )

        {state, world, nil}
    end
  end

  defp human_stable_instruction(world, state) do
    humans = for {name, %{kind: :human}} <- state.participants, do: name
    Instructions.dm_human_stable_instruction(world, humans)
  end
end
