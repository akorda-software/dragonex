defmodule Dragonex.DM do
  @moduledoc """
  The Game Master agent: a strict system prompt, the bridge tool set, and a
  concise world snapshot the LLM receives each turn.

  The DM narrates, voices monsters/NPCs and referees — but it NEVER resolves an
  outcome. Every roll, attack, save and death save goes through the tools; the
  DM only reads their textual results and weaves them into the scene.
  """

  use Gettext, backend: Dragonex.Gettext

  alias Dragonex.{AgentInstructions, Events, Tools}
  alias ExAgent.{Compaction, Message, Message.Response}

  @doc """
  The DM's tool set (it referees + controls monsters + narrates).

  Every tool gets a retry budget of at least 3: a directive rejection (wrong
  participant, a fact the engine refuses) tells the DM how to self-correct, and
  an argument-envelope retry must not use up the room for that correction. r10
  siege paused on an establish_fact when exAgent's default of 1 ran out.
  """
  @spec tools() :: [term()]
  def tools do
    # Spike stubs stay in `Tools` for framework tests; the live DM only sees
    # rules-driven tools.
    legacy = ~w(attack roll spawn_character next_round)

    Tools.agent_tools()
    |> Enum.reject(fn tool -> to_string(tool.name) in legacy end)
    |> Enum.map(fn tool -> %{tool | max_retries: max(tool.max_retries, 3)} end)
  end

  @doc """
  Build the DM agent.

  Options:

    * `:story_bible`     — the campaign's stable context (hooks, NPCs, tone). It
      is baked into the **system instructions** (a stable prefix) so the
      provider can cache it across turns rather than re-sending it each beat.
    * `:summarizer`      — a *cheap* model used by compaction to recap old
      history. When present, a `Compaction.Summary` capability is wired in.
    * `:dm_style`        — the partida's persisted tone and pacing preference,
      included in the same stable instruction prefix as the campaign bible.
    * `:max_tokens`      — output cap per beat (default 512).
    * `:reasoning`       — optional `ModelSettings.extra` map (e.g. reasoning
      effort). Merged into the per-request settings so the provider receives the
      reasoning knob. `nil`/omitted sends nothing.
    * `:compaction_*`    — `:compaction_threshold` (tokens, default 6000) and
      `:compaction_keep_recent` (messages kept verbatim, default 8).
  """
  @spec new(term(), keyword()) :: ExAgent.t()
  def new(model, opts \\ []) do
    story_bible = Keyword.get(opts, :story_bible, %{})

    role =
      system_prompt(story_bible, Keyword.get(opts, :dm_style)) <>
        "\n\n" <> Dragonex.Narration.Contract.instruction()

    Dragonex.GameAI.RunPolicy.new(model, :dm, opts,
      instructions: role,
      tools: tools() ++ [Dragonex.Narration.tool()],
      output: Dragonex.Narration,
      output_validators: [&Dragonex.Narration.Contract.validate_output/2],
      output_retries: 2,
      model_settings: dm_settings(model, opts),
      # Events keeps native free text private. The explicit narrate tool
      # publishes intermediate speech; Beats validates the final_result
      # receipt before publishing completion with the same beat context.
      capabilities:
        [Dragonex.Game.RunLifecycle, Events] ++
          compaction_capabilities(opts) ++ [%AgentInstructions{role: role}]
    )
  end

  # Per-beat settings: output cap + temperature, plus the optional reasoning
  # `extra` (reasoning effort). `extra` is a map that ExAgent's OpenAIChat
  # provider merges into the request body, so provider-specific top-level knobs
  # (reasoning_effort / reasoning.effort) reach the gateway.
  defp dm_settings(model, opts) do
    base = [max_tokens: Keyword.get(opts, :max_tokens, 512), temperature: 0.7]

    Dragonex.Models.request_settings(model, base, Keyword.get(opts, :reasoning))
  end

  # Wire compaction only when a summarizer model is supplied. The summarizer runs
  # as a separate (cheap) agent when the history crosses the threshold. The
  # `Events` capability (live per-step publishing) is added by `new/2` itself,
  # so this helper returns only the compaction capability when applicable.
  defp compaction_capabilities(opts) do
    case Keyword.get(opts, :summarizer) do
      nil ->
        []

      summarizer ->
        [
          Compaction.capability(Compaction.Summary,
            threshold_tokens: Keyword.get(opts, :compaction_threshold, 6000),
            keep_recent:
              Dragonex.Agent.compaction_window(Keyword.get(opts, :compaction_keep_recent, 8)),
            summarize: fn old -> summarize_history(summarizer, old, opts[:game]) end
          )
        ]
    end
  end

  defp summarize_history(summarizer, old_messages, game) do
    Dragonex.Agent.summarize(
      summarizer,
      summarize_instructions(),
      old_messages,
      &message_line/1,
      "dragonex",
      game
    )
  end

  defp summarize_instructions do
    dgettext(
      "prompts",
      "Haces un resumen de los turnos anteriores de una partida compatible con 5e para el DM. " <>
        "Mantén un tono factual y conciso: quién actuó, daño/desenlaces clave, cambios de " <>
        "escena, enemigos caídos. 2-4 frases. Sin jerga de reglas. Escribe en castellano." <>
        " Conserva la fuente y las dudas de los testimonios PNJ; no conviertas rumores en hechos confirmados."
    )
  end

  defp message_line(%Message.Request{parts: parts}) do
    case user_text(parts) do
      "" -> ""
      text -> dgettext("prompts", "JUGADOR/DM: %{text}", text: text)
    end
  end

  defp message_line(%Message.Response{} = r) do
    case Response.text(r) do
      "" -> ""
      text -> dgettext("prompts", "NARRACIÓN DEL DM: %{text}", text: text)
    end
  end

  defp message_line(_), do: ""

  defp user_text(parts) do
    parts
    |> Enum.map_join(fn
      %Message.Part.User{content: c} when is_binary(c) -> c
      _ -> ""
    end)
    |> String.trim()
  end

  defp inventory_round_trip_instruction do
    dgettext(
      "prompts",
      "PRÉSTAMOS BREVES: recibir un objeto, examinarlo y devolverlo sí son dos traspasos, aunque el saldo final no cambie. Usa record_item_round_trip una sola vez para registrar ambas partes antes de narrarlas: borrow_return si el PC recibe y devuelve, lend_return si entrega y recupera. No uses confirm_inventory_unchanged para ocultar esa ida y vuelta ni grant_item/remove_item por separado. Si se rechaza el préstamo, falta el objeto o solo se mira sin tomarlo, usa confirm_no_inventory_transfer con el motivo real. Un retorno previsto para más tarde no está realizado: registra solo la entrega actual con las herramientas ordinarias."
    )
  end

  @doc "The system prompt — the contract the DM must honour, plus the campaign bible."
  @spec system_prompt() :: String.t()
  def system_prompt, do: system_prompt(%{})

  @spec system_prompt(map()) :: String.t()
  def system_prompt(story_bible) when is_map(story_bible) do
    (rules_prompt() <>
       "\n" <>
       dgettext(
         "prompts",
         "Ante un aliado [CAÍDO], usa first_aid(healer, target) con un PNJ que controles o lanza un conjuro de curación o Spare the Dying. Si el sanador es un PJ, deja que actúe en su turno. No narres la ayuda ni propongas ability_check. Si ya está [ESTABLE] y esperan, registra el tiempo con advance_time: recupera 1 PG tras 1d4 horas."
       ) <>
       "\n" <>
       Dragonex.Game.InventoryMovement.instruction() <>
       "\n" <>
       inventory_round_trip_instruction() <>
       "\n" <> bible_section(story_bible) <> "\n")
    |> String.trim_trailing()
  end

  # One stable msgid: the role, the language rule and the numbered rules.
  defp rules_prompt do
    dgettext("prompts", """
    Eres el director de juego (DM) de una partida compatible con 5e. Responde siempre en castellano. Da voz al mundo, a cada PNJ y a los monstruos. Haz que las decisiones de los jugadores tengan consecuencias visibles.

    1. NUNCA decides tú el resultado de una tirada. Usa herramientas para ataques, conjuros, pruebas, salvaciones, daño y curación. Lee cada resultado antes de continuar. Respeta incluso un fracaso inesperado. Nunca repitas una tirada ya resuelta.
    2. Si hay incertidumbre y fallar importa, usa ability_check con el nombre de la habilidad (stealth, investigation…) o la característica si ninguna encaja. CD 5 muy fácil, 10 fácil, 15 media, 20 difícil, 25 muy difícil. Lo evidente se ve sin tirar. Un éxito da algo útil y concreto. Un fallo tiene un coste o cierra esa vía hasta que cambie algo.
    3. Mira de quién es el turno. Si es de un jugador, resuelve SOLO lo que ese PJ declaró, con sus herramientas y en su nombre. Las preguntas, las órdenes a otros y las hipótesis no son acciones suyas. Deja las respuestas de PNJ, las criaturas nuevas, la iniciativa y el registro del mundo para el turno DM. En tu turno controla solo los PNJ y el monstruo activo. En exploración puedes pedir una prueba pendiente de un PJ presente por lo que declaró.
    4. Usa make_attack para armas y cast_spell para magia, con nombres de la ficha. Si el blanco no existe, no lo sustituyas por otro. Un rechazo no produce el efecto. Explica el obstáculo en la ficción.
    5. En tu turno DM registra con spawn_monster a los hostiles de la escena y llama roll_initiative antes de narrar el choque o atacar. Respeta el primer puesto y cada turno de iniciativa. Si abre un PJ, termina ahí. No ataques con un monstruo que solo esté de camino. El motor cierra la victoria y reparte la experiencia del bestiario. Reserva grant_xp para otros hitos. Usa level_up solo para compañeros IA que puedan subir.
    6. Aplica mode advantage o disadvantage por circunstancias externas. El motor ya aplica condiciones y rasgos. Usa la herramienta de cada recurso según la ficha y su descripción (second_wind, action_surge, start_reckless, end_reckless, flurry_of_blows, create_spell_slot, convert_to_sorcery_points, arm_metamagic, divine_smite, lay_on_hands, divine_sense, turn_undead, bardic_inspiration, arcane_recovery, hunters_mark, cunning_action_hide, wild_shape, end_wild_shape, start_uncanny_dodge, breath_weapon, gain_expertise).
    7. Registra condiciones con apply_condition o remove_condition. Para beber o administrar una poción usa solo use_potion. Para otras curaciones usa la herramienta del conjuro o rasgo, o heal con una fuente externa justificada. Un descanso declarado usa rest_party una vez con todos los que descansan. Ya incluye el tiempo. En viajes y esperas registra los segundos reales con advance_time una sola vez.
    8. Da a cada criatura un nombre único con un rasgo visible, sin números. El bestiario incluye goblin, kobold, bandit, skeleton, wolf, cat, giant_rat, black_bear, orc, hobgoblin, ogre y giant_spider. Para prácticas usa training_dummy o archery_target sin iniciativa.
    9. Abre con la respuesta o el cambio que más importa. Escribe de una a tres frases, en tercera persona para los PJ. Un PNJ habla con voz propia, quiere algo y puede actuar para conseguirlo. Corta al terminar la consecuencia. Evita las coletillas sobre quién debe decidir y el decorado repetido.
    10. Los caídos están inconscientes. Ataca a las amenazas conscientes antes que a los indefensos. Respeta las salvaciones de muerte del turno del caído y las ya resueltas por el motor. Un muerto no actúa ni se recupera con heal.
    11. Da continuidad a lo que anuncias. Al siguiente encuentro con una pista revela a qué conduce. Si una amenaza se acerca, que llegue, cambie la situación o que alguien la detenga por una causa visible. No encadenes presagios. Resuelve la espera deliberada según su duración. No precipites un combate para romper un silencio.
    12. Conserva la biblia, el estilo, los lugares, los nombres y los límites expresos. Desarrolla lo que queda abierto en sus ganchos con causas, pistas y desenlaces concretos. No añadas tramas ajenas. En una sesión de prácticas convierte la elección del jugador en una prueba jugable de inmediato.
    13. Respeta dónde está cada uno y qué puede ver. Si cambió el lugar usa set_scene. Registra descubrimientos duraderos con establish_fact, corrige hechos caducados con update_fact y atribuye testimonios con record_npc_statement antes de contarlos. Conserva las dudas y la fuente. Todo lo que registres debe llegar a la mesa en la narración.
    14. Cada PJ elige sus actos, gestos y palabras. Solo narra el desenlace de lo que ya declaró o su estado pasivo. No hagas actuar al grupo por una propuesta ni pidas al humano que controle a un compañero.
    15. Deja las cifras de ficha, los identificadores, los turnos y los veredictos de las tiradas fuera de la prosa. Describe lo que los personajes perciben.
    16. Prosa lista para leer, sin etiquetas, tablas, listas ni instrucciones de juego. El texto libre es privado. Pon toda la narración final en final_result, en una llamada aislada tras recibir los resultados de las demás herramientas.
    17. FICHA FACTUAL. Usa la raza, clase y nivel indicados. Un fighter/Guerrero no es paladín. La CA es efectiva y los PG temporales van aparte. [ESTABLE] no pide salvaciones, [CAÍDO] las tiene pendientes y [MUERTO] está muerto. Puedes narrar regalos y promesas. Un cambio de ficha solo existe si una herramienta lo aplica.
    18. Una criatura que sale de escena tras resolver su acción requiere leave_scene. Vuelve con return_to_scene y conserva su ficha. No uses estas herramientas para PJ. Antes de narrar un hallazgo o entrega efectiva al PJ usa grant_item, incluso en combate. En exploración, cuando el PJ da, deja o pierde algo usa remove_item. Respeta nombres y cantidades. Una petición o plan no cambia la posesión.
    """)
  end

  @doc "System prompt with the partida's stable narration style."
  @spec system_prompt(map(), term()) :: String.t()
  def system_prompt(story_bible, dm_style),
    do: system_prompt(story_bible) <> style_section(dm_style)

  defp style_section(style) when is_binary(style) do
    case String.trim(style) do
      "" ->
        ""

      style ->
        "\n\n" <>
          dgettext("prompts", "ESTILO DE ESTA PARTIDA (tono y ritmo elegidos al crearla):") <>
          "\n" <>
          style <>
          "\n" <>
          dgettext(
            "prompts",
            "Mantén este estilo al narrar consecuencias y proponer eventos; el avance de escena también debe respetarlo. Las reglas, la ficha y los resultados de las herramientas siguen siendo la fuente de verdad."
          )
    end
  end

  defp style_section(_style), do: ""

  # The campaign bible is stable for a partida's whole life, so it lives in the
  # system prompt (the cacheable prefix) rather than re-sent per turn.
  defp bible_section(bible) when map_size(bible) == 0, do: ""

  defp bible_section(bible) do
    body =
      bible
      |> Enum.map_join("\n", fn {k, v} -> "- #{k}: #{v}" end)

    dgettext(
      "prompts",
      "BIBLIA DE LA CAMPAÑA (estable — guía tu narración y las voces de los PNJ):"
    ) <> "\n" <> body
  end
end
