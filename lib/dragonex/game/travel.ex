defmodule Dragonex.Game.Travel do
  @moduledoc """
  Identify an immediate journey in the player's own declaration. A named
  destination suffices. Otherwise two consecutive journeys are needed.
  No time or movement is applied here.
  """

  # r10 F: «sigo las huellas hacia el norte» six times, 0 set_scene, and the
  # DM described the same tracks each time. Two travel declarations in a row
  # by the table are owed an arrival.
  # r11: «subo un peldaño», "get her across the water" also travel; the
  # first version only knew tracks and compass points (0 notes in r11).
  # r12 (0/6 again): third person («Thane sube hasta el siguiente escalón»),
  # infinitives («quiero subir por el borde»), slopes and ledges, and in
  # English "reach the village", "take you straight to the well".
  @travel_es ~r/(?<!no )(?<!sin )\b(?:sigo|seguimos|sigamos|sigue|siguen|seguir|continúo|continuamos|continúa|rastreo|rastreamos|rastrea|rastrear)\b[^.!?]{0,60}\b(?:rastro|huellas?|pisadas|senda|sendero|camino|pista)\b|(?<!no )(?<!sin )\b(?:avanzo|avanzamos|avanza|avanzan|avanzar|voy|vamos|va|van|ir|camino|caminamos|camina|caminar|me dirijo|nos dirigimos|se dirige|se dirigen|dirigirnos|parto|partimos|parte|partir|seguimos|sigo|sigue|seguir)\b[^.!?]{0,40}\b(?:hacia|al|a la|por el|por la|hasta)\s+(?:el\s+|la\s+)?(?:norte|sur|este|oeste|camino|sendero|senda|pueblo|aldea|plaza|torre|cripta|molino|barranco|claro|río|puente|arroyo|cauce|cueva|refugio|cresta|humo|campamento|vado|orilla)\b|(?<!no )(?<!sin )\b(?:subo|subimos|sube|suben|subir|bajo|bajamos|baja|bajan|bajar|cruzo|cruzamos|cruza|cruzan|cruzar|atravieso|atravesamos|atraviesa|atravesar|vadeo|vadeamos|vadea|vadear|desciendo|descendemos|desciende|descender|trepo|trepamos|trepa|trepar)\b[^.!?]{0,40}\b(?:escaleras?|escal[oó]n(?:es)?|peldaños?|rellano|piso|planta|puente|río|arroyo|vado|torrente|galería|túnel|pozo|ladera|colina|loma|cuesta|pendiente|borde|barranco|muralla|grieta|umbral)\b/iu
  @travel_en ~r/(?<!not )(?<!n't )(?<!n’t )\b(?:follow|follows|following|track|tracks|tracking|keep following)\b[^.!?]{0,60}\b(?:tracks?|trail|prints|footprints|path|road|signs?)\b|(?<!not )(?<!n't )(?<!n’t )\b(?:head|heads|heading|go|goes|going|walk|walks|walking|move|moves|moving|press on|presses on|continue|continues|set off|sets off)\b[^.!?]{0,40}\b(?:north|south|east|west|down the (?:road|path|trail)|along the (?:road|path|trail))\b|(?<!not )(?<!n't )(?<!n’t )\b(?:climb|climbs|climbing|go|goes|going|head|heads|heading|get|gets|getting|make our way|makes (?:his|her|their) way|move|moves|moving|wade|wades|wading|cross|crosses|crossing|descend|descends|descending)\b[^.!?]{0,40}\b(?:(?:up|down) the (?:stairs|steps|ladder|stairway|slope|hill|ravine|bank)|across the (?:water|brook|river|stream|bridge|ford|log)|over the (?:wall|bridge|brook|river|stream|ridge)|into the (?:tunnel|cave|gallery|shaft|woods|forest|crypt|tower|mill|village))\b|(?<!not )(?<!n't )(?<!n’t )\b(?:reach|reaches|get to|gets to|make it to|head (?:back )?to|heads (?:back )?to|go back to|walk (?:\w+ )?to|walks (?:\w+ )?to|lead (?:\w+ )?to|leads (?:\w+ )?to|escort (?:\w+ )?to|take (?:you|her|him|them|it) (?:straight |back )?to|(?:head|heads|heading|go|goes|going|walk|walks|walking|move|moves|moving|start|starts) (?:back )?(?:toward|towards))\s+(?:(?:the|our|his|her|their)\s+)?(?:village|town|square|well|mill|tower|crypt|gate|wall|camp|ravine|clearing|road|bridge|river|ford|keep|chapel|inn|tavern|farm|cave|smoke|ridge|brook|stream|bank)\b|(?<!not )(?<!n't )(?<!n’t )\b(?:cross|crosses|crossing|wade|wades|wading|follow \w+ across) (?:first|over|across to the (?:far|other) (?:bank|side)|to the (?:far|other) (?:bank|side))\b|\bacross to the (?:far|other) (?:bank|side)\b/iu

  # r14 (0/6 again): one declaration that names where the party goes is
  # enough («vamos hacia el molino», "we head back to the village").
  @travel_dest_es ~r/\b(?:hacia|hasta|al|a la|a las|a los)\s+(?:(?:el|la|los|las|nuestro|nuestra)\s+)?(?:norte|sur|este|oeste|pueblo|aldea|plaza|torre|cripta|molino|barranco|claro|río|puente|cueva|refugio|campamento|vado|orilla|posada|taberna|granja|capilla|pozo|muralla|cresta|bosque)\b/iu
  @travel_dest_en ~r/\b(?:toward|towards|to|into)\s+(?:(?:the|our|his|her|their)\s+)?(?:north|south|east|west|village|town|square|well|mill|tower|crypt|gate|wall|camp|ravine|clearing|bridge|river|ford|keep|chapel|inn|tavern|farm|cave|ridge|woods|forest)\b/iu

  # Check the subject of the matched motion, not whether an unrelated
  # first-person verb appears anywhere else in the declaration. Spanish
  # finite verbs can stand alone. English motion needs an immediate subject.
  @first_es ~r/^(?:sigo|seguimos|sigamos|continúo|continuamos|rastreo|rastreamos|avanzo|avanzamos|voy|vamos|camino|caminamos|me dirijo|nos dirigimos|parto|partimos|subo|subimos|bajo|bajamos|cruzo|cruzamos|atravieso|atravesamos|vadeo|vadeamos|desciendo|descendemos|trepo|trepamos)\b/iu
  @want_es ~r/\b(?:quiero|queremos|voy a|vamos a|intento|intentamos|decido|decidimos)(?:\s+\p{L}+mente)?\s*$/iu
  @subject_en ~r/\b(?:(?:we|I)(?:['’]ll|\s+(?:will|want to|try to|keep|start to|decide to))?|let['’]s|let us)(?:\s+(?:now|back|carefully|slowly|quietly|cautiously))?\s*$/iu
  @condition ~r/\b(?:once|when|after|if|unless|cuando|en cuanto|una vez que|después de que|antes de que|si|hasta que|a menos que)\b/iu
  @defer ~r/^\W*(?:before|until|antes de|después de)\b/iu
  @negative ~r/\b(?:no|sin|nunca|never|not|don['’]t|won['’]t)\s*$/iu

  def pending?(actions, locale) do
    case actions |> Enum.take(-2) |> Enum.map(&journey(&1, locale)) do
      [_, :destination] -> true
      [:destination] -> true
      [first, :travel] when first != nil -> true
      _ -> false
    end
  end

  defp journey(%{actor: actor, payload: %{"text" => text} = payload}, locale)
       when is_binary(text) and is_binary(actor) do
    unless payload["phase"] in ["combat", :combat] or String.contains?(text, "?") do
      text
      |> String.split(~r/[.!?;…\n]/u, trim: true)
      |> Enum.reject(&(Regex.match?(@condition, &1) or Regex.match?(@defer, &1)))
      |> Enum.reduce(nil, fn clause, previous ->
        if previous == :destination, do: previous, else: motion(clause, actor, locale) || previous
      end)
    end
  end

  defp journey(_, _), do: nil

  defp motion(clause, actor, locale) do
    {travel, dest} =
      if locale == :en,
        do: {@travel_en, @travel_dest_en},
        else: {@travel_es, @travel_dest_es}

    travel
    |> Regex.scan(clause, return: :index)
    |> Enum.find_value(fn [{start, len}] ->
      before = binary_part(clause, 0, start)
      action = binary_part(clause, start, len)

      if not Regex.match?(@negative, before) and own?(before, action, actor, locale) do
        if Regex.match?(dest, action), do: :destination, else: :travel
      end
    end)
  end

  defp own?(before, action, actor, locale) do
    self? =
      if locale == :en,
        do: Regex.match?(@subject_en, before),
        else: Regex.match?(@first_es, action) or Regex.match?(@want_es, before)

    self? or String.downcase(String.trim_trailing(before)) == String.downcase(actor)
  end
end
