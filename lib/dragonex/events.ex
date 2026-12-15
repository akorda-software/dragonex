defmodule Dragonex.Events do
  @moduledoc """
  ExAgent capability that publishes a beat's intermediate text and tool
  declarations **as they happen**, so the chat timeline fills in live instead of
  collapsing into one block at the end of the beat.

  ## Why this exists

  ExAgent's loop discards the assistant text emitted alongside a tool call (it
  only keeps the text of the *final* tool-free response). For us that means the
  per-action "declarations" — a bot PC saying *"Cubro al herido"* before firing,
  or the DM describing a monster's charge before the attack — were silently
  dropped, which is a big part of why bot turns felt invisible.

  This capability hooks `after_model_request/4`, receives the completed `Response`, and whenever the model produced text it persists a
  `:narration` event (intermediate speech and final wrap-up) and
  broadcasts a PubSub signal so the LiveView re-renders immediately.

  Runs with structured Dragonex.Narration output use explicit validated publication
  via Narration.Contract instead. Their free response text stays private and
  unchanged in the native continuation, including corrective output retries.

  Literal human NPC questions can use `publish_speech/3` without a model
  request. General manual actions still run the resolver's tools, but their
  voice comes from the durable declaration in deps.beat.human_declaration.
  Model text is removed from that response without changing native tool parts
  or metadata. Only a completed, nonempty response publishes the source once.

  ## Per-beat context

  Capabilities are baked into the agent at construction time, but the values we
  need (game_id, turn_id, actor, round, phase) change every beat. We thread
  them through `ctx.deps.beat`, which `Dragonex.Game.run_beat/5` populates
  per turn. When `deps.beat` is absent (unit tests of the agent itself) the
  capability is a no-op.

  Character names are refreshed from SharedState before publishing speech.
  If a tool changes the roster, the next model request also refreshes the
  table before new text deltas arrive, preserving newly registered voices.

  A nonempty, tool-free response carries `complete: true` unless the provider
  reports truncation or filtering. Recovery can then settle the same durable
  actor checkpoint without requesting or publishing its final speech again.
  Intermediate and legacy speech never imply that the beat has finished.
  A locally published literal question is complete speech; its pending NPC
  conversation still proceeds through the usual beat settlement and handoff.
  """

  use ExAgent.Capability

  alias Dragonex.{Games, Text, World}
  alias Dragonex.Game.Participants
  alias ExAgent.Message.Response
  alias ExAgent.Message.Part
  alias ExAgent.Session.SharedState

  @pubsub Dragonex.PubSub

  @impl true
  def before_model_request(_cap, request, %{deps: %{beat: beat} = deps}) do
    Dragonex.I18n.adopt(deps)
    if live_context(beat, deps) != beat, do: broadcast_updated(beat.game_id)
    {:ok, request}
  end

  def before_model_request(_cap, request, _ctx), do: {:ok, request}

  @impl true
  def after_model_request(_cap, response, %{output: %{mode: :text}}, %{deps: %{beat: beat} = deps}) do
    complete = complete_response?(response)
    human = human_declaration(beat)

    response =
      if human do
        parts = Enum.reject(response.parts, &match?(%Part.Text{}, &1))
        %{response | parts: if(complete, do: parts ++ [%Part.Text{content: human}], else: parts)}
      else
        response
      end

    if (is_nil(human) or complete) and Dragonex.Game.RunLifecycle.alive?(deps) and
         not Dragonex.Game.WaitResolution.waiting?(deps) and
         not Dragonex.Game.NPCMemoryResolution.waiting?(deps) and
         not Dragonex.Game.InventoryResolution.waiting?(deps) do
      publish_speech(deps, Response.text(response), complete)
    end

    {:ok, response}
  end

  def after_model_request(_cap, response, _request, _ctx), do: {:ok, response}

  defp complete_response?(response),
    do:
      Response.tool_calls(response) == [] and
        response.finish_reason == :stop and
        String.trim(Response.text(response)) != ""

  defp human_declaration(%{human_declaration: text}) when is_binary(text) and text != "",
    do: text |> Text.sanitize_utf8() |> String.trim()

  defp human_declaration(_), do: nil

  @doc "Publish speech; durable manual input keeps its words, model text uses roster-aware sanitization."
  def publish_speech(deps, raw, complete) when is_binary(raw) and is_boolean(complete) do
    do_publish_speech(deps, raw, complete)
    :ok
  end

  @doc "Publish final speech and return the actual public text, or why nothing was published."
  def publish_completed_speech(deps, raw) when is_binary(raw),
    do: do_publish_speech(deps, raw, true)

  @doc "Publish explicit intermediate speech without completing the actor beat."
  def publish_intermediate_speech(deps, raw) when is_binary(raw),
    do: do_publish_speech(deps, raw, false)

  defp do_publish_speech(%{game_owner: owner} = deps, raw, complete) when is_pid(owner) do
    if Process.alive?(owner),
      do: GenServer.call(owner, {:publish_narration, deps, raw, complete}),
      else: {:error, :cancelled}
  end

  defp do_publish_speech(%{beat: %{game_id: game_id, actor: actor}} = deps, raw, complete) do
    with {:ok, text, payload} <- prepare_speech(deps, raw, complete),
         {:ok, _} <- Games.append_event(game_id, :narration, actor, "all", payload) do
      broadcast_updated(game_id)
      {:ok, text}
    end
  end

  @doc "Prepare sanitized speech without publication or a World write."
  def prepare_speech(%{beat: %{actor: actor} = beat} = deps, raw, complete)
      when is_binary(raw) and is_boolean(complete) do
    beat = live_context(beat, deps)

    # Typed player input is already an intent, not model prose. Preserve its
    # words (including mentions of others and dice); only repair UTF-8. Every
    # model-origin speech still goes through the roster-aware Text.scrub.
    scrubbed =
      human_declaration(beat) ||
        raw
        |> String.trim()
        |> Text.scrub(actor,
          pc_names: beat[:pc_names] || [],
          character_names: beat[:character_names] || [],
          wait_for_human: beat[:wait_for_human] == true and not acted?(deps),
          resolving: beat[:resolving] || []
        )

    echo_of = if human_declaration(beat), do: [], else: beat[:echo_of] || []
    text = Dragonex.SpeechEcho.drop_echoed_sentences(scrubbed, echo_of)

    cond do
      text == "" ->
        {:error, :empty_speech}

      # r14 D: a beat that only restated what the table had already read was
      # published whole (dropping it all leaves nothing). Send it back once.
      (beat[:narration_retries] || 0) == 0 and
        Dragonex.SpeechEcho.fully_echoed?(scrubbed, echo_of) and
          Dragonex.RollLog.first_echo?(deps[:roll_log]) ->
        {:error, :echoed_speech}

      not Dragonex.Game.RunLifecycle.alive?(deps) ->
        {:error, :cancelled}

      true ->
        # Speech — literal human questions, model declarations and the final
        # wrap-up — is ALWAYS narration. We used to split into :action (mid-beat) vs
        # :narration (final), but :action is reserved for the HUMAN's chat-input
        # text, and rendering DM/bot speech as :action made it show up as a
        # "💭 declared intent" chip in the UI, which looked broken. Now both
        # flow through :narration and the timeline reads as continuous prose
        # from each actor. turn_id is carried so the UI keeps them grouped in
        # the right turn block.
        payload = %{
          text: text,
          turn_id: beat.turn_id,
          round: beat[:round],
          phase: beat[:phase],
          complete: complete
        }

        payload =
          if human_declaration(beat),
            do: Map.put(payload, :kind, :human_declaration),
            else: payload

        {:ok, text, payload}
    end
  end

  @doc """
  After a manual player's declaration that the engine resolved with dice — or
  rejected — the resolver's own closing text becomes a short DM narration of
  the outcome, so the player reads what their roll did (or why it could not
  happen) and not only the dice card. The human
  voice stays their literal words. Returns `[]` or `[{"dm", payload}]`.
  """
  def consequence(
        %{beat: %{actor: actor} = beat} = deps,
        raw,
        %{kind: :human_declaration} = payload,
        true
      )
      when is_binary(raw) do
    beat = live_context(beat, deps)
    others = Enum.reject(beat[:pc_names] || [], &(&1 == actor))

    text =
      raw
      |> String.trim()
      |> Text.scrub("dm", pc_names: others, character_names: beat[:character_names] || [])

    # r6 arena: the resolver decided on its own that Magic Missile had no
    # target, called no tool and the declared spell vanished. A declared
    # attack or spell is owed its explanation even when nothing ran.
    explained? =
      rolled?(deps) or
        ((rejected?(deps) or declares_attack_or_spell?(payload.text)) and
           String.contains?(text, actor))

    if explained? and text != "" and text != payload.text and
         not voices_player?(text, actor, beat) do
      # `rejected` tells the DM's next note an engine refusal from a closure
      # that simply skipped the tools (r14 E #10).
      [
        {"dm",
         %{payload | text: text}
         |> Map.put(:kind, :consequence)
         |> Map.put(:rejected, rejected?(deps))}
      ]
    else
      engine_refusal(deps, payload)
    end
  end

  def consequence(_deps, _raw, _payload, _complete), do: []

  # r15 E: five Magic Missiles refused for want of slots; the resolver's
  # account was scrubbed («slots left») or skipped the name, so the player
  # saw nothing and declared it again. The engine's own reason is published.
  defp engine_refusal(deps, payload) do
    with false <- rolled?(deps),
         message when is_binary(message) <- rejection_message(deps),
         # A missing target is the DM's to register (INTENCIÓN PENDIENTE).
         false <- missing_target?(message),
         [first | _] <- String.split(message, ~r/(?<=[.!?])\s+|\s+\(/u, parts: 2),
         text when text != "" <-
           first
           |> String.replace(~r/^(?:RECHAZADO|REJECTED)\s*[—:-]\s*/u, "")
           |> String.trim()
           |> String.trim_trailing(".")
           |> then(&if(&1 == "", do: "", else: upcase_first(&1) <> ".")) do
      [
        {"dm",
         %{payload | text: text}
         |> Map.put(:kind, :consequence)
         |> Map.put(:rejected, true)}
      ]
    else
      _ -> []
    end
  end

  # The consequence is the DM's third-person account: quoted speech would put
  # words in the player's mouth. Restating the declared action with its outcome
  # («Vex drops down the ladder and searches the ditch… finding boot prints») is
  # the point; r9 dropped those and the DM re-rolled a successful search.
  defp voices_player?(text, _actor, _beat), do: String.match?(text, ~r/[«»“”"]/u)

  # r10: «loose papers» (D #174) published an unrolled consequence and a
  # healing nobody could cast (E #253) did not. «lanzar», «fire» and «loose»
  # now need a missile or spell nearby; healing and prayer count.
  # r14 C #248: «lista para lanzarlo… ¡dispárale ahora!» (clitics) was missed.
  @declared_attack_or_spell ~r/\b(?:conjuro|conjurar|ataco|atacar|disp[aá]r(?:o|ar|a|ale|arle|ales|arles)|apunto|golpeo|golpear|apuñalo|curo|curar|sano|sanar|rezo|rezar|bendigo|cast|casting|attack|shoot|strike|stab|swing|heal|pray|bless)\b|\blanz(?:o|ar|a)(?:lo|la|le|los|las|les)?\b[^.!?]{0,30}\b(?:conjuro|hechizo|rayo|dardos?|proyectil|flechas?|jabalina|daga|hacha|piedra|llamas?|fuego|escarcha|misil|bola|truco|palabra)\b|\b(?:fire|loose)\b\s+(?:at\b|(?:an?|another|my|the|his|her)\s+(?:\w+\s+)?(?:arrow|bolt|shot|volley|crossbow|bow|sling))/iu

  @doc false
  def declares_attack_or_spell?(text) when is_binary(text),
    do: Regex.match?(@declared_attack_or_spell, text)

  def declares_attack_or_spell?(_), do: false

  # r15 (0/3, one fabricated fight): «tell the archers to shoot…», «before I
  # cast again», «swing it wide» are not the actor's own attack. Quotes,
  # orders to others and subordinate clauses are removed before matching.
  @not_own_attack [
    ~r/«[^»]*»|“[^”]*”|"[^"]*"/u,
    ~r/\b(?:tell|tells|order|orders|ask|asks|signal|signals|digo|dice|ordeno|ordena|pido|pide|mando|manda|indico|indica)\b[^.!?;]*/iu,
    ~r/\b(?:before|after|once|when|whenever|until|if|unless|antes de(?: que)?|después de(?: que)?|en cuanto|cuando|si|hasta que|una vez que)\b[^,.!?;]*/iu,
    ~r/\bswings?\s+(?:it\s+|them\s+)?(?:open|wide|shut)\b|\bswings?\s+(?:the|that|this)\s+(?:gate|door|shutter|lid|hatch)\b/iu
  ]

  @doc """
  The declaration without quoted speech, orders to others and subordinate
  clauses: what the actor does themself now. r16 B #82: «"Shoot where the
  arrow came from"» made the attack guard stab the goblin.
  """
  @spec own_action_text(String.t()) :: String.t()
  def own_action_text(text) when is_binary(text),
    do: Enum.reduce(@not_own_attack, text, &Regex.replace(&1, &2, " "))

  # r11 B-4: a retried beat replays the committed death save; its dice live
  # in the failed attempt's log, so the replay itself counts as rolled.
  @rolling_tools ~w(make_attack cast_spell ability_check make_death_save first_aid
                    spiritual_weapon_attack action_surge flurry_of_blows breath_weapon
                    second_wind use_potion turn_undead roll_dice)

  defp rolled?(%{roll_log: %{recorder: recorder}}) when is_pid(recorder) do
    Process.alive?(recorder) and
      (Dragonex.RollLog.entries(recorder) != [] or
         Enum.any?(Dragonex.RollLog.replays(recorder), &(to_string(&1) in @rolling_tools)))
  catch
    :exit, _ -> false
  end

  defp rolled?(_deps), do: false

  # The engine accepted a declared action of this actor this beat: its prose
  # narrates what the engine did, not a solo execution.
  defp acted?(%{roll_log: %{recorder: recorder}} = deps) when is_pid(recorder) do
    rolled?(deps) or
      (Process.alive?(recorder) and
         Enum.any?(Dragonex.RollLog.successes(recorder), &(to_string(&1) in @rolling_tools)))
  catch
    :exit, _ -> false
  end

  defp acted?(_deps), do: false

  # Without dice, a rejected declaration (a weapon not carried, a spell not
  # known) would otherwise vanish: the player only saw their own words.
  # Only a rule rejection of the declared action itself counts (a weapon, a
  # spell, a target); a resolver misusing a DM tool is protocol noise, and the
  # explanation must name the actor in third person (checked by the caller).
  @declared_action_tools ~w(make_attack cast_spell first_aid ability_check spiritual_weapon_attack
                            action_surge flurry_of_blows breath_weapon lay_on_hands turn_undead
                            hunters_mark wild_shape divine_smite second_wind use_potion bardic_inspiration)

  defp rejected?(%{roll_log: %{recorder: recorder}}) when is_pid(recorder) do
    Process.alive?(recorder) and
      Enum.any?(Dragonex.RollLog.rejections(recorder), fn {tool, _} ->
        to_string(tool) in @declared_action_tools
      end)
  catch
    :exit, _ -> false
  end

  defp rejected?(_deps), do: false

  defp rejection_message(%{roll_log: %{recorder: recorder}}) when is_pid(recorder) do
    if Process.alive?(recorder) do
      recorder
      |> Dragonex.RollLog.rejections()
      |> Enum.filter(fn {tool, _} -> to_string(tool) in @declared_action_tools end)
      |> List.last()
      |> case do
        {_tool, message} when is_binary(message) -> message
        _ -> nil
      end
    end
  catch
    :exit, _ -> nil
  end

  defp rejection_message(_deps), do: nil

  defp missing_target?(message) do
    String.starts_with?(message, [
      "no existe",
      Gettext.dgettext(Dragonex.Gettext, "engine", "no existe el objetivo"),
      Gettext.dgettext(Dragonex.Gettext, "engine", "no existe el personaje: %{name}", name: "")
    ])
  end

  defp upcase_first(text) do
    {first, rest} = String.split_at(text, 1)
    String.upcase(first) <> rest
  end

  # A previous tool response may have registered a character during this same
  # beat. Resolve names against the committed World before persisting speech;
  # the construction snapshot is only a fallback for standalone/test runners.
  defp live_context(beat, %{state: %SharedState{} = shared}) do
    case SharedState.read(shared) do
      {:ok, %World{} = world} ->
        Map.merge(beat, %{
          pc_names: Participants.pc_names(world),
          character_names: Map.keys(world.characters)
        })

      _ ->
        beat
    end
  catch
    :exit, _ -> beat
  end

  defp live_context(beat, _deps), do: beat

  defp broadcast_updated(game_id) do
    Phoenix.PubSub.broadcast(@pubsub, "dragonex:game:#{game_id}", {:game_updated, game_id})
  rescue
    _ -> :ok
  end
end
