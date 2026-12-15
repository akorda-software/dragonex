defmodule Dragonex.Game.Instructions do
  @moduledoc """
  The per-turn instruction strings stitched onto a beat's prompt.

  An instruction tells the acting agent what to do this turn — the base text the
  guardrails (`Dragonex.Game.Guardrails`) amend. These are pure string builders,
  extracted from `Dragonex.Game` so the prompt copy lives apart from the
  turn-loop orchestration.
  """

  use Gettext, backend: Dragonex.Gettext

  @doc """
  The instruction for a human-controlled participant proposing an action: it
  directs the model to resolve the declared text by the rules, acting AS that
  participant (never a monster — the control guard would reject it).
  """
  @spec human_instruction(String.t(), String.t()) :: String.t()
  @spec human_instruction(String.t(), String.t(), map() | nil) :: String.t()
  def human_instruction(name, text, conversation \\ nil),
    do:
      dgettext(
        "prompts",
        "Es el turno de %{name}. Estás resolviendo SOLO lo que %{name} acaba de declarar, actuando COMO %{name}. " <>
          "En CADA herramienta el atacante/conjurador/quien DEBE ser \"%{name}\" (nunca un monstruo — RECHAZADO). " <>
          "%{name} declara: \"%{text}\". " <>
          "Resuelve solo las reglas declaradas mediante las herramientas necesarias. " <>
          "Si el objetivo declarado aún no tiene ficha en el estado, no lo crees ni lo ataques: " <>
          "cierra con la confirmación; el DM lo registrará y abrirá la iniciativa. " <>
          "La voz de %{name} la publica el motor desde su declaración literal; termina con una confirmación breve. " <>
          "NO añadas palabras, decisiones, gestos ni consecuencias a la declaración de %{name}. " <>
          "NO hables ni actúes por otros PCs (ni diálogo, ni gestos, ni que te sigan). " <>
          "NO des voz a PNJs: si %{name} les habla, termina cuando %{name} termina de hablar — el DM responde.",
        name: name,
        text: if(text == "", do: dgettext("prompts", "(pasa)"), else: text)
      ) <>
        " " <>
        dgettext(
          "prompts",
          "Si %{name} declara herir a un objetivo presente con un arma o un conjuro, aunque lo ligue a moverse " <>
            "(«rodeo al lobo para clavarle la daga», «en cuanto esté en posición, le ataco»), en combate es moverse " <>
            "y atacar en ESTE turno: resuélvelo con make_attack o cast_spell, no como solo movimiento. " <>
            "Un conjuro utilitario sobre un objeto o lugar (Mano de mago, Luz, Reparar, Prestidigitación, " <>
            "Detectar magia…) también se lanza ahora: cast_spell con el objeto como target («la reja»), " <>
            "aunque no sea una criatura; el DM narra qué ocurre.",
          name: name
        ) <>
        " " <>
        human_question_instruction(name, conversation) <>
        dgettext(
          "prompts",
          "NO saltes el tiempo ni cambies de lugar (nada de 'media hora después', caminatas, llegadas, set_scene): " <>
            "quédate aquí. El viaje y la respuesta del mundo los narra el DM. " <>
            "Responde en castellano."
        )

  defp human_question_instruction(name, %{"from" => from, "world_recipient" => recipient})
       when name == from do
    dgettext(
      "prompts",
      "Pregunta ya registrada por el motor para %{recipient}; el DM responderá. " <>
        "No llames request_response ni sustituyas la pregunta. Narra solo la pregunta de %{name}.",
      recipient: recipient,
      name: name
    ) <> " "
  end

  defp human_question_instruction(name, %{"from" => from, "recipients" => recipients})
       when name == from do
    dgettext(
      "prompts",
      "Pregunta ya registrada por el motor para %{recipients}. " <>
        "No vuelvas a llamar request_response ni sustituyas la pregunta. " <>
        "Narra solo la pregunta de %{name}; cada compañero responderá en su propio turno.",
      recipients: Enum.join(recipients, ", "),
      name: name
    ) <> " "
  end

  defp human_question_instruction(name, _) do
    dgettext(
      "prompts",
      "En EXPLORACIÓN, si la declaración PREGUNTA explícitamente a otros PCs presentes, llama " <>
        "request_response con recipients (nombres canónicos, en el orden pedido) y question (la pregunta real). " <>
        "Narra solo la pregunta de %{name}; cada compañero responderá en su propio turno. " <>
        "No llames request_response por una mera mención, por PNJs, ni en combate.",
      name: name
    ) <> " "
  end

  @doc "Inventory confirmation belongs to the exploration DM beat, including after human narration."
  def inventory_instruction(world, actor, events \\ [])

  def inventory_instruction(%{phase: :exploration}, "dm", events) do
    "\n\n" <>
      dgettext(
        "prompts",
        "CONSISTENCIA DE INVENTARIO: este es TU turno DM. Comprueba el stock real antes de narrar un " <>
          "traspaso. Registra cada recogida o devolución al PJ con grant_item y cada entrega o abandono con " <>
          "remove_item, aunque el narrador humano ya lo describiera. No dupliques ni confirmes planes. Si " <>
          "completa un encargo, registra con establish_fact quién tiene ahora el objeto y dónde, sin anunciar " <>
          "el cierre."
      ) <>
      recent_inventory_action(events)
  end

  def inventory_instruction(%{phase: :exploration}, actor, _events) do
    "\n\n" <>
      dgettext(
        "prompts",
        "Este es el turno de %{actor}: grant_item y remove_item pertenecen al posterior " <>
          "turno DM y el motor los rechazará aquí. Narra la intención de recoger o entregar " <>
          "sin confirmar que cambió la posesión; esa respuesta del mundo corresponde al DM.",
        actor: actor
      )
  end

  def inventory_instruction(_, _, _), do: ""

  @doc "Canonical surroundings and discoveries are confirmed by the DM, even after human resolution."
  def fact_instruction(%{phase: :exploration}, "dm") do
    "\n\n" <>
      dgettext(
        "prompts",
        "MEMORIA DE DESCUBRIMIENTOS: lo que sugiere el narrador humano no demuestra un hecho. Registra lo " <>
          "duradero antes de narrarlo con establish_fact, los testimonios con record_npc_statement y el lugar " <>
          "actual con set_scene si cambió. No dupliques. Corrige lo obsoleto con update_fact."
      )
  end

  def fact_instruction(%{phase: :exploration}, actor) do
    "\n\n" <>
      dgettext(
        "prompts",
        "Este es el turno de %{actor}: establish_fact y set_scene pertenecen al " <>
          "posterior turno DM y el motor las rechaza si intentas usar esas herramientas aquí. " <>
          "Resuelve solo tus reglas y narra tu intención u observación, sin confirmar por tu " <>
          "cuenta hechos nuevos del mundo. La respuesta y el registro canónico corresponden al DM.",
        actor: actor
      )
  end

  def fact_instruction(_, _), do: ""

  @doc "Keep secondhand claims attributed even after earlier prose or a summary overstates them."
  def testimony_instruction(world, actor) do
    if Enum.any?(world.facts, &Dragonex.NPCStatement.attributed?/1) do
      "\n\n" <>
        dgettext(
          "prompts",
          "FUENTES Y CERTEZA: los testimonios siguen sin confirmar aunque la prosa anterior los dé por " <>
            "ciertos. Si una entrada posterior aclara qué vio la fuente o quién se lo contó, conserva esa " <>
            "precisión y sus dudas sin borrar otras versiones."
        ) <>
        " " <>
        testimony_voice(actor)
    else
      ""
    end
  end

  defp testimony_voice("dm") do
    dgettext(
      "prompts",
      "Atribuye lo contado a la voz del PNJ. No lo presentes como observación de los PCs."
    )
  end

  defp testimony_voice(actor) do
    dgettext(
      "prompts",
      "Como %{actor}, di «según» la fuente. Reserva «lo vimos» para lo que presenciasteis.",
      actor: actor
    )
  end

  defp recent_inventory_action(events) do
    recent = events |> Enum.reverse() |> Enum.filter(&(Map.get(&1, :visible_to) in ["all", "dm"]))
    action = Enum.find(recent, &(&1.type == :action))
    previous_dm = Enum.find(recent, &(&1.type == :narration and &1.actor == "dm"))

    if action && (is_nil(previous_dm) || action.seq > previous_dm.seq) do
      text = action.payload["text"] || ""

      "\n" <>
        dgettext(
          "prompts",
          "Última declaración pendiente de consecuencias del mundo — %{actor}:",
          actor: action.actor
        ) <>
        " " <>
        Dragonex.Text.scrub(String.slice(text, 0, 1800), action.actor)
    else
      ""
    end
  end

  @doc """
  The companions keep answering the same request without anything changing
  (r9 F: «compara la marca del collar» ×8, the same non-answer ×8). The
  conversation branch used to shadow the stall detector entirely.
  """
  def dm_conversation_stall_instruction(request) do
    dgettext(
      "prompts",
      "%{from} preguntó a sus compañeros: %{question}. La conversación ya da vueltas sin que cambie nada. " <>
        "No recapitules respuestas ni repitas el ambiente. Si la duda se resuelve examinando, comparando o acercándose, " <>
        "di qué haría falta en la ficción y, si un PJ ya lo está intentando, pide su prueba con ability_check y narra lo que descubre. " <>
        "Si no, introduce UN cambio concreto del mundo que les dé algo nuevo que decidir. " <>
        "No respondas por PCs ni inventes sus gestos. Sé BREVE (1-3 frases) y responde en castellano.",
      from: request["from"],
      question: request["question"]
    )
  end

  def dm_conversation_instruction(%{"from" => from, "world_recipient" => recipient} = request) do
    dgettext(
      "prompts",
      "%{from} preguntó a %{recipient}: %{question}. " <>
        "Responde como ese PNJ en 1-3 frases con información concreta del mundo. " <>
        "Si aportas información duradera del PNJ, usa record_npc_statement antes de narrarla: conserva quién lo afirma, sus dudas y de quién lo supo. " <>
        "No conviertas una versión o rumor en hecho confirmado ni inventes certezas para llenar la respuesta. " <>
        "No hables por PCs ni decidas sus acciones. El jugador espera aquí tu respuesta; " <>
        "no ha decidido viajar ni ejecutar otro plan. Conserva esta escena y responde en castellano.",
      from: from,
      recipient: recipient,
      question: request["question"]
    )
  end

  def dm_conversation_instruction(request) do
    dgettext(
      "prompts",
      "%{from} preguntó a sus compañeros: %{question}. " <>
        "Las intervenciones ya están en el historial con su propia voz; si alguien no pudo responder, no inventes su respuesta. " <>
        "Una conversación entre PCs no es un atasco ni exige novedades. El motor devolverá la palabra a %{from}. " <>
        "No recapitules sus respuestas ni repitas la descripción del ambiente. " <>
        "Narra una consecuencia concreta si realmente la hay, o responde si un PNJ también recibió una pregunta. " <>
        "Si nada más necesita respuesta, basta una frase breve con un detalle concreto de la escena. " <>
        "No añadas gestos PNJ, utensilios, sonidos, luces u hora del día solo para decorar el cierre. " <>
        "No abras otra pregunta al grupo. No respondas por PCs ni inventes sus gestos. " <>
        "No conviertas una petición de opinión en viaje, combate o gasto de magia. " <>
        "El jugador aún no ha decidido partir ni ejecutar un plan. Mantén esta escena y responde en castellano.",
      from: request["from"],
      question: request["question"]
    )
  end

  # r16 A #259: «¿puedes decirme qué pieza falta? Yo voy a buscar en la mesa
  # algo que sirva de contrapeso» — the question went to Lyra, and the DM's
  # conversation turn («basta una frase breve») never resolved the search.
  @own_action_es ~r/\b(?:voy|vamos) a (?!por\b|hacia\b|al?\b)\p{L}+(?:r|rlo|rla|rle|rme)\b|\b(?:busco|buscamos|recojo|cojo|examino|registro|reviso|rebusco|abro|empujo|levanto|muevo|retiro|pruebo|tanteo)\b/iu
  @own_action_en ~r/\b(?:I'll|I’ll|I will|I'm going to|I’m going to|I am going to|let me|we'll|we’ll)\s+(?!go\b|head\b|walk\b)\p{L}+|\bI (?:search|pick|grab|open|check|examine|lift|move|push|take|test|try|feel)\b/iu

  @doc """
  Own action pending in a conversation turn: the human asked a companion or a
  PNJ something and, in the same declaration, said they do something
  themselves. That action is owed a resolution. Empty when nothing matches,
  dice were already rolled for that player since, or the DM already narrated
  after it (once per declaration).
  """
  @spec conversation_own_action_note([map()], map()) :: String.t()
  def conversation_own_action_note(events, %{"from" => from}) when is_list(events) do
    with %{} = voice <-
           events
           |> Enum.reverse()
           |> Enum.find(
             &(&1.type == :narration and &1.actor == from and
                 &1.payload["kind"] in ["human_declaration", :human_declaration])
           ),
         false <-
           Enum.any?(
             events,
             &(after?(&1, voice) and
                 ((&1.type == :dice and &1.actor == from) or
                    (&1.type == :narration and &1.actor == "dm")))
           ),
         action when is_binary(action) <- own_action_sentence(voice.payload["text"]) do
      "\n\n" <>
        dgettext(
          "prompts",
          "ACCIÓN PROPIA PENDIENTE: además de preguntar, %{from} declaró «%{action}». Resuélvela ahora " <>
            "(con la tirada que toque si el resultado es incierto) y di qué consigue; no la cierres con una " <>
            "frase de ambiente.",
          from: from,
          action: action
        )
    else
      _ -> ""
    end
  end

  def conversation_own_action_note(_events, _request), do: ""

  defp own_action_sentence(text) when is_binary(text) do
    text
    |> String.split(~r/(?<=[.!?])\s+|[«»"“”]/u, trim: true)
    |> Enum.map(&String.trim/1)
    |> Enum.reject(&(String.ends_with?(&1, "?") or &1 == ""))
    |> Enum.find(&(Regex.match?(@own_action_es, &1) or Regex.match?(@own_action_en, &1)))
  end

  defp own_action_sentence(_), do: nil

  # r13 D #174: «I rest a hand on the table» cost the party an hour.
  @rest_intent ~r/\b(?:descans(?:o|amos|ar|emos|ad)(?!\s+(?:la|el|mi|su|sus|mis|tu|una|un)\s+(?:mano|manos|brazo|brazos|cabeza|peso|espalda|pie|pies|codo|hombro|frente|mirada|vista|dedos?)\b)|(?:hacemos|hago|tomamos|tomo) (?:un |una )?(?:descanso|pausa|respiro)|acampamos|nos tumbamos a dormir|(?:we|I|let's|let us|we'll|we will|I'll|I will|we should|we can|we must)\s+(?:take an? (?:short |long |hour's )?rest|rest(?!\s+(?:a|my|his|her|their|our|the|one)\s+(?!while\b|bit\b|moment\b|little\b|few\b|spell\b|hour\b))|make camp|camp)\b|(?:short|long) rest)/iu

  defp rest_intent?(text) when is_binary(text), do: Regex.match?(@rest_intent, text)
  defp rest_intent?(_), do: false

  # The engine's rest message («hace un descanso corto», "takes a short rest").
  defp rest_note?(%{type: type, payload: payload}) when type in [:system, :dice] do
    text = to_string(payload["note"] || payload["reason"] || "")
    Regex.match?(~r/descanso (?:corto|largo)|short rest|long rest/iu, text)
  end

  defp rest_note?(_), do: false

  defp after?(%{seq: a}, %{seq: b}) when is_integer(a) and is_integer(b), do: a > b
  defp after?(_, _), do: false

  @doc "Arrival owed after a travel declaration with a destination, or two in a row (exploration only)."
  @spec travel_note([map()], World.t()) :: String.t()
  def travel_note(events, %{phase: :exploration}) when is_list(events) do
    actions = Enum.filter(events, &(&1.type == :action))

    with true <- Dragonex.Game.Travel.pending?(actions, Dragonex.I18n.locale()),
         %{actor: who, payload: %{"text" => b}} = last <- List.last(actions),
         true <- dm_turns_after(events, last) <= 1 do
      "\n\n" <>
        dgettext(
          "prompts",
          "VIAJE PENDIENTE: %{who} quiere avanzar («%{text}»). Resuélvelo ya: " <>
            "advance_time con lo que dure el trayecto y set_scene con el lugar al que llegan (de la biblia " <>
            "si encaja), o haz que el rastro termine en algo concreto (un objeto, un PNJ, un peligro). " <>
            "No vuelvas a describir el mismo rastro sin llegar.",
          who: who,
          text: Dragonex.Text.scrub(String.slice(b, 0, 200))
        )
    else
      _ -> ""
    end
  end

  def travel_note(_events, _world), do: ""

  defp dm_turns_after(events, %{seq: seq}) when is_integer(seq) do
    Enum.count(
      events,
      &(&1.type == :turn and &1.actor == "dm" and &1.payload["kind"] in ["start", :start] and
          is_integer(&1.seq) and &1.seq > seq)
    )
  end

  defp dm_turns_after(_events, _event), do: 0

  @doc "The default DM instruction for its turn. Names the live combat slot when set."
  @spec dm_instruction() :: String.t()
  @spec dm_instruction(String.t() | nil) :: String.t()
  def dm_instruction(combatant \\ nil)

  def dm_instruction(combatant) when is_binary(combatant) and combatant != "" do
    dgettext(
      "prompts",
      "Actúa SOLO por %{combatant} en su turno de iniciativa. Resuelve su acción con la herramienta " <>
        "correspondiente y narra solo su efecto en una o dos frases. No repitas el golpe anterior ni " <>
        "anuncies quién sigue. Responde en castellano.",
      combatant: combatant
    )
  end

  def dm_instruction(_),
    do:
      dgettext("prompts", "Actúa solo por los monstruos y PNJ cuyo turno sea.") <>
        " " <>
        dm_instruction_tail()

  @doc """
  Pending-intent note for the DM beat that follows a human turn whose declaration
  was published without any engine roll (e.g. an attack on a creature that had
  no sheet yet). Inventory and questions are excluded: the DM confirms
  possession and answers. When that turn already published a consequence, the
  note instead says the action is resolved and quotes it, so the DM does not
  narrate it again. Empty when the previous actor turn rolled without a
  consequence, was not a human declaration, or another actor acted in between.
  """
  def unresolved_human_intent(events) when is_list(events) do
    case previous_actor_turn(events) do
      %{actor: actor, payload: %{"turn_id" => turn_id}} when actor != "dm" ->
        same_turn = Enum.filter(events, &(&1.payload["turn_id"] == turn_id))

        voice =
          Enum.find(
            same_turn,
            &(&1.type == :narration and &1.payload["kind"] == "human_declaration")
          )

        # A published consequence (the resolver narrated the outcome or why the
        # engine refused it) already resolved the turn.
        consequence =
          Enum.find(
            same_turn,
            &(&1.type == :narration and &1.payload["kind"] in ["consequence", :consequence])
          )

        explained? = consequence != nil or Enum.any?(same_turn, &(&1.type == :dice))

        cond do
          # r10 E #138/#253/#267, C #286: «descansamos» was read as narration
          # and nobody rested. A declared rest is the DM's rest_party to call.
          voice && rest_intent?(voice.payload["text"]) &&
              not Enum.any?(events, &(after?(&1, voice) and rest_note?(&1))) ->
            "\n\n" <>
              dgettext(
                "prompts",
                "DESCANSO DECLARADO: %{actor} quiere descansar («%{text}»). Es una acción declarada, no ambiente: " <>
                  "si nada lo impide, resuélvelo AHORA con rest_party (short = 1 h si les quedan dados de golpe; " <>
                  "si no, ofrece el largo, 8 h). Si algo lo impide, narra qué en la ficción.",
                actor: actor,
                text: voice.payload["text"]
              )

          # r14 E #10: Magic Missile at a straw dummy with no sheet was closed
          # as «not yet registered» and the DM got YA RESUELTA, so the spell was
          # never cast. A declared attack or spell that rolled nothing is still
          # owed: the DM registers the target and lets it resolve.
          voice && consequence && consequence.payload["rejected"] in [false, "false"] &&
            not Enum.any?(same_turn, &(&1.type == :dice)) &&
              offensive?(voice.payload["text"]) ->
            "\n\n" <>
              dgettext(
                "prompts",
                "OBJETIVO PENDIENTE: %{actor} declaró un ataque o conjuro («%{text}») y el motor no tiró nada. " <>
                  "Si el objetivo es una criatura o un blanco presente sin ficha, regístralo ahora con spawn_monster " <>
                  "(un blanco de práctica o la criatura que sea) para que %{actor} lo resuelva en su próximo turno; " <>
                  "no narres el resultado tú y no tires iniciativa por esto: registra solo el blanco declarado. " <>
                  "Si no puede ser (no está, no se ve), dilo en una frase.",
                actor: actor,
                text: voice.payload["text"]
              )

          # r10: ~15 of 32 published consequences were narrated again by the
          # next DM beat, whose tail still says «resolve the last declaration».
          voice && consequence ->
            "\n\n" <>
              dgettext(
                "prompts",
                "YA RESUELTA: la declaración de %{actor} ya está resuelta y narrada en la mesa: «%{text}». " <>
                  "No la repitas ni la parafrasees y no vuelvas a tirar por ella. Añade solo la reacción " <>
                  "del mundo que aporte algo nuevo, o cierra en una frase breve.",
                actor: actor,
                text: consequence.payload["text"]
              ) <>
              open_question_note(voice.payload["text"])

          voice && not explained? ->
            "\n\n" <>
              dgettext(
                "prompts",
                "INTENCIÓN PENDIENTE: La declaración de %{actor} no aplicó reglas ni tiradas del motor " <>
                  "(«%{text}»). Si era un ataque, conjuro o prueba, no narres su resultado " <>
                  "como ocurrido (impacto, fallo, daño): pertenece al turno de %{actor}. Prepara la situación " <>
                  "con las herramientas que te correspondan.",
                actor: actor,
                text: voice.payload["text"]
              )

          # A companion's turn: the human's resolved turn may still be fresh.
          voice == nil ->
            still_resolved_note(events)

          true ->
            ""
        end

      _ ->
        still_resolved_note(events)
    end
  end

  # r12 D #65: a companion that only kept watch acted between the human's
  # resolved turn and this DM beat, and the DM narrated the consequence a third
  # time. The resolved note holds until the next human declaration, for the
  # next few actor turns.
  @resolved_span 4
  defp still_resolved_note(events) do
    starts =
      events
      |> Enum.filter(&(&1.type == :turn and &1.payload["kind"] in ["start", :start]))
      |> Enum.reverse()
      |> Enum.take(@resolved_span * 2)
      |> MapSet.new(& &1.payload["turn_id"])

    voice =
      events
      |> Enum.reverse()
      |> Enum.find(&(&1.type == :narration and &1.payload["kind"] == "human_declaration"))

    with %{actor: actor, payload: %{"turn_id" => turn_id}} <- voice,
         true <- MapSet.member?(starts, turn_id),
         %{payload: %{"text" => text}} <-
           Enum.find(
             events,
             &(&1.payload["turn_id"] == turn_id and &1.type == :narration and
                 &1.payload["kind"] in ["consequence", :consequence])
           ) do
      "\n\n" <>
        dgettext(
          "prompts",
          "YA RESUELTA: la declaración de %{actor} ya está resuelta y narrada en la mesa: «%{text}». " <>
            "No la repitas ni la parafrasees y no vuelvas a tirar por ella. Añade solo la reacción " <>
            "del mundo que aporte algo nuevo, o cierra en una frase breve.",
          actor: actor,
          text: text
        )
    else
      _ -> ""
    end
  end

  # r14 (A, D): «¿Quién te dio el anillo?» folded into a resolved declaration
  # was never answered; YA RESUELTA said «add only something new».
  defp open_question_note(text) when is_binary(text) do
    case Regex.scan(~r/[¿"«“]?[^.!?¿«»"“”]{3,160}\?/u, text) |> List.last() do
      [question] ->
        " " <>
          dgettext(
            "prompts",
            "Su pregunta sigue abierta: «%{question}». Si iba dirigida a un PNJ, que responda ahora con su voz.",
            question:
              question
              |> String.trim()
              |> String.trim_leading("«")
              |> String.trim_leading("¿")
              |> then(&if(Dragonex.I18n.locale() == :en, do: &1, else: "¿" <> &1))
          )

      _ ->
        ""
    end
  end

  defp open_question_note(_), do: ""

  @support ~r/\b(?:curo|curar|sano|sanar|rezo|rezar|bendigo|bendecir|heal|heals|pray|prays|bless|blesses)\b/iu
  defp offensive?(text) when is_binary(text) do
    own = Dragonex.Events.own_action_text(text)
    Dragonex.Events.declares_attack_or_spell?(own) and not Regex.match?(@support, own)
  end

  defp offensive?(_), do: false

  # The actor turn before the DM's current one (the last :turn start is the DM's).
  defp previous_actor_turn(events) do
    events
    |> Enum.filter(&(&1.type == :turn and &1.payload["kind"] in ["start", :start]))
    |> Enum.reverse()
    |> case do
      [%{actor: "dm"}, previous | _] -> previous
      _ -> nil
    end
  end

  @doc "Pacing for a timed wait recognized by the engine, rather than an exploration stall."
  def dm_wait_instruction do
    dgettext(
      "prompts",
      "ESPERA DELIBERADA: resuelve la espera que el jugador ya declaró, aquí y por su duración real. " <>
        "Esperar deliberadamente es una decisión, no un atasco. Puede mantenerse el ambiente sin añadir novedades. " <>
        "No cierres investigaciones ni retires PNJs fuera de escena solo para hacer avanzar la trama. " <>
        "No inventes horas transcurridas, cierres de lugares o viajes por el mero paso de este intervalo. " <>
        "El reloj es relativo y no determina la hora del día. Conserva la hora narrativa ya establecida. " <>
        "La espera no garantiza tranquilidad: un suceso coherente con la campaña puede interrumpirla; " <>
        "registra solo el tiempo realmente transcurrido y describe esa interrupción."
    ) <>
      " " <>
      dm_agency_instruction() <>
      " " <> dgettext("prompts", "Narra en 1-3 frases y responde en castellano.")
  end

  defp dm_instruction_tail,
    do:
      dgettext(
        "prompts",
        "Resuelve lo pendiente de la última declaración. Si hay una pregunta, da la respuesta en la voz de " <>
          "quien la recibió. Si hay una acción de resultado incierto con riesgo, usa ability_check una sola " <>
          "vez. Aprovecha los resultados ya publicados sin repetirlos. Muestra algo concreto y nuevo que " <>
          "cambie lo que pueden hacer. Si hay pelea, registra a los hostiles con spawn_monster antes de " <>
          "roll_initiative."
      ) <>
        objective_met_line() <>
        " " <>
        dm_agency_instruction() <>
        " " <>
        dgettext(
          "prompts",
          "Responde en castellano en 1-3 frases. Termina en la consecuencia y omite coletillas de turno o " <>
            "ambiente."
        )

  defp dm_agency_instruction do
    dgettext(
      "prompts",
      "Respeta el estilo de partida. No decidas acciones ni traslados de los PCs. Una propuesta sigue " <>
        "abierta hasta que el jugador elija. Sí narra el desenlace de lo que ya declaró."
    )
  end

  @doc """
  Special DM instruction fired when we detect post-combate limbo — combate
  ended but the timeline hasn't moved past it. The DM is FORCED to advance:
  invoke a new threat, change scene, introduce a PNJ with news. The "¿qué
  hacéis?" open question is explicitly banned here because that's exactly
  what creates the loop where every PC re-declares "seguimos con lo siguiente".
  """
  @spec dm_post_combat_instruction(Dragonex.World.t() | nil) :: String.t()
  def dm_post_combat_instruction(world \\ nil),
    do:
      dgettext(
        "prompts",
        "AVANCE OBLIGATORIO: el combate acaba de terminar. Narra primero sus secuelas en el mundo " <>
          "(los caídos, lo que queda a la vista, el estado de los heridos según el resumen) y después " <>
          "mueve la escena con UNA de estas opciones:\n" <>
          "1. Lo que el combate deja al descubierto: un rastro, un objeto, un camino o un detalle nuevo.\n" <>
          "2. Un PNJ que llega, reacciona o habla con información que pida respuesta.\n" <>
          "3. set_scene(\"<situación actualizada>\") si el entorno cambió o los PCs ya decidieron ir a otro sitio."
      ) <>
        threat_option(
          world,
          dgettext(
            "prompts",
            "4. Solo si la historia ya los tenía en camino, nuevos hostiles con spawn_monster."
          )
        ) <>
        "\n\n" <>
        dgettext("prompts", "No termines preguntando '¿qué hacéis?'.") <>
        " " <>
        dm_agency_instruction() <>
        "\n" <>
        dgettext(
          "prompts",
          "Sé BREVE (2-4 frases) y responde en castellano."
        )

  # A worn party gets the respite note instead of a "new hostiles" option.
  defp threat_option(world, line, opts \\ []) do
    case world && Dragonex.Rules.Encounter.party_strain(world) do
      {:worn, _} -> ""
      _ -> if Keyword.get(opts, :no_threat), do: "", else: "\n" <> line
    end
  end

  @doc """
  True when the last table turn was a successful Stealth check or a failed
  lore check (Arcana, History, Religion, Nature): r10 B #55 turned an unseen
  scout into an ambush and C #41 answered a failed Arcana with a monster.
  The advance then offers no spawn.
  """
  @spec threat_unfair?([map()]) :: boolean()
  def threat_unfair?(events) when is_list(events) do
    events
    |> Enum.reverse()
    |> Enum.drop_while(&(&1.type == :turn and &1.actor == "dm"))
    |> Enum.take_while(&(not (&1.type == :turn and &1.actor == "dm")))
    |> Enum.any?(fn
      %{type: :dice, payload: %{"kind" => "check", "reason" => reason, "outcome" => outcome}}
      when is_binary(reason) ->
        (outcome == "success" and Regex.match?(~r/stealth|sigilo/iu, reason)) or
          (outcome == "failure" and
             Regex.match?(~r/arcan|history|historia|religi|nature|naturaleza/iu, reason))

      _ ->
        false
    end)
  end

  @discovery_reason ~r/arcan|histor|religi|natur|investigaci|investigation|percep|perspicacia|insight|supervivencia|survival/iu

  @doc """
  r12 (A 3/4, C 3/3, F 2/3): an AI companion's successful discovery check
  since the DM's last turn was never paid off; the companion is told the DM
  reveals it, so the DM must. `companion?` says whether an actor is an AI PC.
  """
  @spec pending_finding_note([map()], (String.t() -> boolean()), (String.t() -> boolean())) ::
          String.t()
  def pending_finding_note(events, companion?, human? \\ fn _ -> false end)
      when is_list(events) do
    successes =
      events
      |> Enum.reverse()
      |> Enum.drop_while(&(&1.type == :turn and &1.actor == "dm"))
      |> Enum.take_while(&(not (&1.type == :turn and &1.actor == "dm")))
      |> Enum.reverse()
      |> Enum.flat_map(fn
        %{
          type: :dice,
          actor: actor,
          payload:
            %{"kind" => "check", "outcome" => "success", "who" => actor, "reason" => reason} = p
        }
        when is_binary(reason) ->
          if Regex.match?(@discovery_reason, reason),
            do: [{actor, "#{actor}: #{reason} #{p["total"]}"}],
            else: []

        _ ->
          []
      end)

    findings = for {actor, line} <- successes, companion?.(actor), do: line
    human = for {actor, line} <- successes, human?.(actor), do: line
    companion_finding_note(findings) <> human_finding_note(human)
  end

  defp companion_finding_note([]), do: ""

  defp companion_finding_note(findings),
    do:
      "\n\n" <>
        dgettext(
          "prompts",
          "HALLAZGO PENDIENTE (%{findings}): la prueba salió bien y el compañero espera que tú reveles " <>
            "lo que descubre. Dilo ahora en tu narración: un dato concreto, nuevo y útil (no «no encuentra nada»), " <>
            "y regístralo con establish_fact si es duradero.",
          findings: Enum.join(findings, "; ")
        )

  # r16 C-3, B-5: the human's Investigation 24 or Perception 21 came back as
  # «parece indicar a quién pertenecía» and the next DM turn, told it was
  # already resolved, never completed it.
  defp human_finding_note([]), do: ""

  defp human_finding_note(findings),
    do:
      "\n\n" <>
        dgettext(
          "prompts",
          "PRUEBA GANADA DEL JUGADOR (%{findings}): si lo ya narrado no le dio un dato concreto y útil " <>
            "(un nombre, un lugar, una pista que se pueda seguir), dáselo ahora sin repetir la tirada; " <>
            "«parece», «quizá» o «nada más» no pagan un éxito.",
          findings: Enum.join(findings, "; ")
        )

  @doc """
  Appended to the post-combat and stall instructions when the party is badly
  hurt (r4 audit: the DM kept adding threats and nobody ever rested). Empty
  with hostiles present or a healthy party.
  """
  def worn_party_note(world, opts \\ [])

  def worn_party_note(%Dragonex.World{phase: :exploration} = world, opts) do
    with false <- Dragonex.World.has_living_enemies?(world),
         {:worn, %{hp: hp, max: max} = strain} <- Dragonex.Rules.Encounter.party_strain(world) do
      who =
        case Map.get(strain, :fragile, []) do
          [] -> "#{hp}/#{max}"
          fragile -> Enum.join(fragile, ", ")
        end

      "\n\n" <>
        dgettext(
          "prompts",
          "GRUPO MALHERIDO (%{who} PG): no traigas hostiles que ataquen. Ofrece un respiro creíble: " <>
            "un rincón resguardado, un PNJ que ayuda o un silencio que permite curarse. Si los PCs deciden " <>
            "descansar, resuélvelo con rest_party (short = 1 h, long = 8 h); no esperes a que lo pidan dos veces. " <>
            "Si el humano busca peligro por su cuenta, la respuesta puede ser una amenaza no letal (una alarma, " <>
            "una persecución, un rastro fresco), nunca un ataque. Si una amenaza ya anunciada sigue pendiente " <>
            "(un asalto, refuerzos), no la vuelvas a anunciar: resuélvela por alguien concreto (la guardia la " <>
            "rechaza, el PNJ la aplaza) y dilo claro.",
          who: who
        ) <> long_rest_hint(world) <> worn_escalation(Keyword.get(opts, :streak, 0))
    else
      _ -> hurt_pc_note(world)
    end
  end

  def worn_party_note(_world, _opts), do: ""

  # r16 F: 19 DM turns with the note, 0 rests: the companions' proposals were
  # conditional and the human never picked them up. After 3 prompts the
  # world itself offers a concrete rest, as a question.
  defp worn_escalation(streak) when streak > 3,
    do:
      " " <>
        dgettext(
          "prompts",
          "Llevas %{n} turnos con el grupo malherido y nadie ha descansado: en esta narración un PNJ o el " <>
            "entorno ofrece un descanso concreto (un refugio con puerta, un fuego, un pajar, una guardia que " <>
            "vigila) y termina preguntando directamente al jugador humano si el grupo descansa ahí.",
          n: streak
        )

  defp worn_escalation(_streak), do: ""

  defp long_rest_hint(world) do
    if Dragonex.Rest.short_rest_heals?(world),
      do: "",
      else:
        " " <>
          dgettext(
            "prompts",
            "A los heridos no les quedan dados de golpe: un descanso corto ya no les cura. Si descansan, " <>
              "que sea largo (rest_party long, 8 h), o que alguien les cure."
          )
  end

  # r11 F: Vex spent ~200 events at 5/10 with an unspent hit die while the
  # party total (24/29) never counted as worn. One living PC at half HP or
  # less, with a hit die left, reminds the DM a short rest exists. It does
  # not forbid hostiles (that is the party-wide strain above).
  defp hurt_pc_note(world) do
    hurt =
      for {name, %Dragonex.Character{side: "pc", hp: hp, max_hp: max}} <-
            Dragonex.World.present_characters(world),
          is_integer(hp) and is_integer(max) and max > 0 and hp > 0 and hp * 2 <= max,
          Dragonex.Rest.remaining(world, name) > 0,
          do: "#{name} #{hp}/#{max}"

    if hurt == [] or Dragonex.World.has_living_enemies?(world),
      do: "",
      else:
        "\n\n" <>
          dgettext(
            "prompts",
            "PJ HERIDOS (%{hurt}): les quedan dados de golpe. Si el grupo hace una pausa, ofrece o resuelve " <>
              "un descanso corto con rest_party (short = 1 h).",
            hurt: Enum.sort(hurt) |> Enum.join(", ")
          )
  end

  @doc "Public note when the whole party has died and the epilogue was told."
  def game_over_note,
    do: dgettext("engine", "La partida ha terminado: todo el grupo ha caído.")

  @doc """
  Out of combat with part of the party still on its feet, a stable PC would
  otherwise stay unconscious forever: nobody advances the clock (r2/r3 audit).
  Remind the DM how they wake and that they cannot act meanwhile. Empty in
  combat, with hostiles present, when the whole party is down (that has its
  own instruction) or when no PC is stable.
  """
  def stable_pc_note(%Dragonex.World{phase: :exploration} = world) do
    with false <- Dragonex.World.party_down?(world),
         false <- Dragonex.World.has_living_enemies?(world),
         {name, seconds} <- Dragonex.World.next_recovery(world) do
      "\n" <>
        dgettext(
          "prompts",
          "%{name} sigue inconsciente pero estable: despertará con 1 PG cuando pasen %{seconds} s, " <>
            "o antes si alguien le cura con un conjuro o una poción. No le hagas hablar ni actuar. " <>
            "Si el grupo espera o le carga a cuestas, llama advance_time con el tiempo que pase; " <>
            "si descansan, rest_party ya avanza el reloj.",
          name: name,
          seconds: seconds
        )
    else
      _ -> ""
    end
  end

  def stable_pc_note(_world), do: ""

  @doc """
  The stable, unconscious PC is a human player's: they cannot play at all
  until the clock moves. r6 tavern: ~180 events of companions proposing to
  carry her and a DM narrating the sunset without ever calling advance_time.
  Returns nil unless a human PC is stable out of combat with no hostiles.
  """
  def dm_human_stable_instruction(%Dragonex.World{phase: :exploration} = world, humans) do
    with false <- Dragonex.World.party_down?(world),
         false <- Dragonex.World.has_living_enemies?(world),
         {name, seconds} <- Dragonex.World.next_recovery(world),
         true <- name in humans do
      dgettext(
        "prompts",
        "AVANCE OBLIGATORIO: %{name} está inconsciente pero estable y su jugador no puede jugar hasta que " <>
          "despierte. En este turno: 1) llama advance_time(%{seconds}): sus compañeros le ponen a resguardo y " <>
          "esperan; el motor le devuelve 1 PG al cumplirse el plazo. 2) Narra en 2-3 frases ese tiempo y cómo " <>
          "%{name} abre los ojos, sin decidir lo que hace después. No abras nada nuevo antes de que despierte.",
        name: name,
        seconds: seconds
      )
    else
      _ -> nil
    end
  end

  def dm_human_stable_instruction(_world, _humans), do: nil

  @doc "What a human asked this companion to do, until the companion acts."
  def companion_order_note(order, name, answering? \\ false)

  def companion_order_note({name, from, text}, name, answering?) do
    "\n\n" <>
      dgettext(
        "prompts",
        "%{from} te ha dicho: «%{order}». Si te pide algo, este turno es para eso: hazlo ahora, con las " <>
          "herramientas que hagan falta, o di en personaje por qué no puedes; no lo dejes para luego " <>
          "ni vuelvas a preguntar. Si solo te informa, tenlo en cuenta y no hagas por tu cuenta lo que " <>
          "pidió a otro.",
        from: from,
        order: Dragonex.Text.scrub(text)
      ) <>
      if answering?,
        do:
          " " <>
            dgettext(
              "prompts",
              "La orden prevalece sobre «no hagas tiradas»: si pide examinar, vigilar, rastrear o " <>
                "moverte, hazlo con la herramienta o la tirada que toque y responde de paso en una frase."
            ),
        else: ""
  end

  def companion_order_note(_order, _name, _answering?), do: ""

  @doc "Engine-rolled death saves of this DM turn (dying PCs out of combat)."
  def dying_saves_note([]), do: ""

  def dying_saves_note(messages) do
    "\n\n" <>
      dgettext(
        "prompts",
        "SALVACIÓN DE MUERTE YA TIRADA por el motor al empezar tu turno: %{results} " <>
          "No llames make_death_save. Narra en una frase cómo se le escapa o se aferra la vida, sin contar " <>
          "éxitos ni fallos, " <>
          "y deja que los compañeros lo estabilicen o curen si pueden; mientras siga moribundo " <>
          "e inestable, cada turno tuyo traerá otra tirada.",
        results: Enum.join(messages, " ")
      )
  end

  @doc "Public note when the engine itself moves the clock to a stable PC's recovery."
  def forced_recovery_note(name, seconds) do
    dgettext("engine", "Pasan %{minutes} min; %{name} recupera la consciencia con 1 PG.",
      minutes: max(div(seconds + 59, 60), 1),
      name: name
    )
  end

  @doc "The DM ignored the advance order: the engine advanced it; narrate the awakening only."
  def dm_forced_wake_instruction(name, seconds) do
    dgettext(
      "prompts",
      "%{name} ACABA DE DESPERTAR: el motor ya ha avanzado el reloj %{minutes} min y le ha devuelto 1 PG; " <>
        "no llames advance_time. Narra en 2-3 frases ese tiempo a resguardo y cómo %{name} abre los ojos, " <>
        "sin decidir lo que hace después ni abrir nada nuevo.",
      minutes: max(div(seconds + 59, 60), 1),
      name: name
    )
  end

  @doc """
  Every PC is down out of combat. Nobody at the table can act, so the DM
  resolves the remaining hostiles and moves the clock to the first stable PC's
  recovery (the engine restores 1 HP then); with the whole party dead it closes
  the story with an epilogue and the Game ends.
  """
  @spec dm_party_down_instruction(Dragonex.World.t()) :: String.t()
  def dm_party_down_instruction(world) do
    hostiles =
      world
      |> Dragonex.World.present_characters()
      |> Enum.filter(fn {_, c} -> c.side != "pc" and (c.hp || 0) > 0 end)
      |> Enum.map_join(", ", &elem(&1, 0))

    case {Dragonex.World.party_dead?(world), Dragonex.World.next_recovery(world)} do
      {true, _} ->
        dgettext(
          "prompts",
          "FIN DE LA PARTIDA: todo el grupo ha muerto. Narra en 2-4 frases un epílogo: qué queda " <>
            "en el lugar y cómo recordará el mundo a los caídos. No uses herramientas ni abras nada nuevo."
        )

      {false, {name, seconds}} ->
        dgettext(
          "prompts",
          "TODO EL GRUPO HA CAÍDO: ningún PJ está consciente y nadie puede actuar hasta que pase el tiempo. " <>
            "En este turno: 1) si quedan hostiles en escena (%{hostiles}), decide qué hacen; lo coherente " <>
            "suele ser saquear, marcharse o tomar prisioneros antes que rematar a quien ya no se defiende. " <>
            "Retira con leave_scene a los que se van. 2) Llama advance_time(%{seconds}): pasan las horas " <>
            "hasta que %{name} despierta y el motor le devuelve 1 PG. 3) Narra en 2-4 frases lo que %{name} " <>
            "encuentra al abrir los ojos. No abras combate ni narres acciones de los PJ.",
          hostiles: if(hostiles == "", do: dgettext("prompts", "ninguno"), else: hostiles),
          seconds: seconds,
          name: name
        )

      {false, nil} ->
        dgettext(
          "prompts",
          "TODO EL GRUPO HA CAÍDO y nadie está estable todavía. Si un PNJ presente puede ayudar, " <>
            "usa first_aid con él; si no, narra en 1-2 frases lo que ocurre alrededor sin abrir combate."
        )
    end
  end

  @doc """
  Exploration-stall avance:  @doc \"""
  Exploration-stall avance: the partida has been cycling through pure narration
  with nobody acting (no checks, no spawns, no scene changes). The DM is forced
  to break the statu quo itself rather than re-asking "¿qué hacéis?". Similar
  in spirit to the post-combate instruction but pitched for a stalled
  exploration scene.
  """
  @spec dm_advance_instruction(Dragonex.World.t() | nil, keyword()) :: String.t()
  def dm_advance_instruction(world \\ nil, opts \\ [])

  # A PC is waiting for an answer (r9 A #127, C #142, E #146: the advance
  # turned a question to a villager into a spawn). The move is the answer.
  def dm_advance_instruction(world, opts) when is_list(opts) do
    if Keyword.get(opts, :question) do
      dgettext(
        "prompts",
        "⚠️ AVANCE OBLIGATORIO ⚠️ La escena lleva VARIOS turnos sin que cambie nada en el mundo, " <>
          "y un PJ espera respuesta a su última pregunta. ESTE TURNO la respuesta ES el avance: " <>
          "contesta con algo NUEVO y concreto que cambie lo que saben o pueden hacer (un nombre, un lugar, " <>
          "un rastro, una condición, un precio) y regístralo con record_npc_statement o establish_fact. " <>
          "Si nadie presente puede saberlo, dilo claro y ofrece en la ficción dónde averiguarlo. " <>
          "No traigas enemigos, no repitas lo ya dicho y no abras con '¿qué hacéis?'."
      ) <>
        objective_met_line() <>
        "\n\n" <>
        dm_agency_instruction() <>
        "\n" <>
        dgettext("prompts", "Sé BREVE (2-3 frases). Responde en castellano.")
    else
      advance_options(world, opts)
    end
  end

  # D r9: the errand closed at #123 and 115 events of «the errand is done»
  # followed; the advance had no ending to offer.
  defp objective_met_line,
    do:
      "\n" <>
        dgettext(
          "prompts",
          "Si el objetivo de la biblia ya se cumplió, no lo repitas: cierra el capítulo con un epílogo breve " <>
            "(qué cambia en el lugar y para quién) y deja a la vista UN gancho nuevo que salga de la biblia, " <>
            "sin forzar combate; los PJ decidirán si lo siguen."
        )

  @doc "Prefix for the one retry of a forced advance that left the World unchanged."
  @spec dm_advance_retry_note() :: String.t()
  def dm_advance_retry_note,
    do:
      dgettext(
        "prompts",
        "El AVANCE anterior no cambió nada en el mundo: ni hecho, ni lugar, ni tiempo, ni PNJ, ni objeto. " <>
          "Un presagio no basta. Esta vez el cambio tiene que quedar registrado con una herramienta " <>
          "(establish_fact, set_scene, advance_time, un PNJ o un objeto)."
      ) <> "\n\n"

  defp advance_options(world, opts),
    do:
      dgettext(
        "prompts",
        "⚠️ AVANCE OBLIGATORIO ⚠️ La escena lleva VARIOS turnos sin que cambie nada en el mundo: " <>
          "ni hechos nuevos, ni lugar, ni tiempo, ni objetos. " <>
          "ESTE TURNO DEBES ROMPER EL STATU QUO y mover la partida. NO abras con '¿qué hacéis?'. " <>
          "Otra sombra, ruido o presagio NO cuenta como avance. " <>
          "Elige UNA opción y EJECÚTALA:\n" <>
          "1. Si un PC pidió o intentó algo concreto, RESUÉLVELO ahora (ability_check si puede " <>
          "fallar, lo que encuentran al investigar, la respuesta del PNJ) y muestra su consecuencia.\n" <>
          "2. Un PNJ llega o reacciona con información/urgencia que exija respuesta inmediata.\n" <>
          "3. Un evento ambiental que cambie las condiciones (la puerta cede, suena una alarma, " <>
          "cruje el suelo, se apagan las antorchas…).\n" <>
          "4. set_scene(\"<situación actualizada>\") — describe un cambio del entorno o una " <>
          "localización ya decidida por los PCs; no los traslades por tu cuenta."
      ) <>
        threat_option(
          world,
          dgettext(
            "prompts",
            "5. spawn_monster(\"<kind>\", \"<name>\") — una amenaza que la historia ya anunciaba irrumpe " <>
              "y FUERZA el combate."
          ),
          opts
        ) <>
        objective_met_line() <>
        "\n\n" <>
        dm_agency_instruction() <>
        "\n" <>
        dgettext(
          "prompts",
          "Sé BREVE (2-3 frases): introduce el cambio y TERMINA. Los PCs reaccionarán después. " <>
            "Responde en castellano."
        )
end
