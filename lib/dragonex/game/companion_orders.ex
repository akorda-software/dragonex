defmodule Dragonex.Game.CompanionOrders do
  @moduledoc """
  A human who opens a declaration by naming an AI companion («Thane, ve a por
  Joren», "Vex, hand me the rope") is giving that companion something to do.
  r8 siege: the order came three times and Thane never got a turn, because
  after the DM's answer the floor went back to the human.

  This module only reads events. The order is pending from the human's
  `:action` until the named companion takes a main turn. Questions are not
  orders: those already open a `Conversation` request.
  """

  alias Dragonex.{Games, World}
  alias Dragonex.Game.Participants

  @lookback 60

  @doc "`{companion, from, text}` for the latest unanswered order, or nil."
  def pending(state, %World{phase: :exploration} = world) do
    state.game_id |> Games.recent_events(@lookback) |> pending_in(state, world)
  end

  def pending(_state, _world), do: nil

  @doc false
  def pending_in(events, state, world) do
    manual = fn name ->
      Participants.human?(state, name) and not Participants.ai_pc?(state, name)
    end

    companions =
      state.pc_agents
      |> Map.keys()
      |> Enum.filter(&(World.validate_actor(world, &1) == :ok))

    events
    |> Enum.reverse()
    |> Enum.reduce_while(MapSet.new(), fn event, acted ->
      cond do
        main_turn?(event) ->
          {:cont, MapSet.put(acted, event.actor)}

        # r10 B #85, E #125: a combat order outlived its fight and was served
        # in exploration («nothing left to cover»). A fight starting or ending
        # closes every order given before it.
        combat_boundary?(event) ->
          {:halt, nil}

        event.type == :action and manual.(event.actor) ->
          text = field(event.payload, :text) || ""
          pcs = for {n, %{side: "pc"}} <- world.characters, do: n

          # r10 A #212, E #66, F #139: «Vex, ven aquí… Lyra, examínalo» —
          # every addressed companion gets the order, in the order named.
          order =
            text
            |> addressed(pcs)
            |> Enum.filter(&(&1 in companions and &1 != event.actor))
            |> Enum.find(&(not MapSet.member?(acted, &1)))

          {:halt, order && {order, event.actor, segment(text, order, pcs)}}

        true ->
          {:cont, acted}
      end
    end)
    |> case do
      {_, _, _} = order -> order
      _ -> nil
    end
  end

  # Verbs that aim a line at someone: «le digo a», «miro a», «me giro
  # hacia»; "tell", "whisper to", "glance at", "turn to".
  @directed_es "(?:(?:le|les)\\s+)?(?:digo|dice|susurro|susurra|murmuro|murmura|grito|grita|ordeno|ordena|indico|indica|pido|pide)\\s+a" <>
                 "|(?:miro|mira)\\s+a|(?:me|se)\\s+(?:giro|gira|vuelvo|vuelve)\\s+hacia|(?:hago|hace)\\s+(?:una\\s+)?seña\\s+a"
  @directed_en "(?:tell|tells|asks?|orders?)|(?:says?|whispers?|murmurs?|calls?|shouts?|turns?|nods?|motions?|signals?)\\s+to" <>
                 "|(?:glances?|looks?)\\s+at"

  @doc false
  # Companions given an order in `text`, in the order they are addressed. A
  # vocative opens the text, a sentence or a quoted line («Me giro. —Vex,
  # vigila la puerta», "…the door. Thane, keep watch"), may follow «, and» /
  # «, y», may name several («Thane, Lyra, avanzad»), or a quote is said to
  # them ("I tell Vex: \"cover the door\""). The addressed words up to the
  # end of their sentence or quote must not be a question: those open a
  # `Conversation` instead.
  def addressed(text, names) do
    text = text |> String.trim() |> pair_vocatives(names)

    if names == [] do
      []
    else
      names
      |> addressing_regexes()
      |> scan(text)
      |> Enum.flat_map(fn {at, len, rest_at} ->
        group_text = binary_part(text, at, len)
        rest = binary_part(text, rest_at, byte_size(text) - rest_at)

        if question?(rest), do: [], else: names_in(group_text, names)
      end)
      |> Enum.uniq()
    end
  end

  @doc """
  The words of `text` aimed at `name`: the addressing group and what follows
  it up to the end of that sentence (or the next one when the first is as
  short as «Thane, al frente.»). The full text when `name` is not addressed.
  r11 C #270: with the whole declaration in the note, Thane believed he had
  to cast Lyra's Mage Hand.
  """
  def segment(text, name, names) do
    text = text |> String.trim() |> pair_vocatives(names)

    matches = if names == [], do: [], else: names |> addressing_regexes() |> scan(text)

    # r13 A: «Vex, Lyra, el hombre tiene la esquirla. … Vex, baja y mira.»
    # — every line aimed at the companion counts, not only the first.
    case Enum.filter(matches, fn {at, len, _} ->
           name in names_in(binary_part(text, at, len), names)
         end) do
      [] ->
        text

      mine ->
        Enum.map_join(mine, " ", fn {at, _len, rest_at} ->
          # The next line aimed at someone else ends this one.
          bound =
            Enum.find_value(matches, byte_size(text), fn {next, _, _} ->
              if next >= rest_at, do: next
            end)

          head = binary_part(text, at, rest_at - at)
          rest = binary_part(text, rest_at, bound - rest_at)
          (head <> words_after(rest)) |> String.trim() |> balance_quotes()
        end)
    end
  end

  # «Thane, vigila la puerta."» cut out of a quote keeps no stray closer.
  defp balance_quotes(segment) do
    stray? =
      case String.last(segment) do
        "\"" -> rem(length(String.split(segment, "\"")) - 1, 2) == 1
        "»" -> not String.contains?(segment, "«")
        "”" -> not String.contains?(segment, "“")
        _ -> false
      end

    if stray?, do: segment |> String.slice(0..-2//1) |> String.trim_trailing(), else: segment
  end

  # r12 D #170: «Lyra, you and Vex keep watch» / «Lyra, tú y Vex, vigilad»
  # address both: read as «Lyra, Vex, keep watch».
  defp pair_vocatives(text, []), do: text

  defp pair_vocatives(text, names) do
    alt = names |> Enum.sort_by(&(-String.length(&1))) |> Enum.map_join("|", &Regex.escape/1)

    Regex.replace(
      ~r/\b(#{alt})\s*,\s*(?:you|tú)\s+(?:and|y|e)\s+(?:a\s+)?(#{alt})\b\s*,?/iu,
      text,
      "\\1, \\2,"
    )
  end

  # The sentence after the vocative and the ones that follow it, up to
  # @order_sentences, until the speaker turns to their own plan («Quiero…»,
  # «Yo lo examino», "I'll…") or the quote closes. r13 A: «Lyra, Vex, la
  # esquirla está en mi bolsa. Tenéis que cubrirme.» lost the order itself.
  @sentence ~r/^[^.!?…»"”]*(?:[.!?…]+[»"”]?|[»"”]|$)/u
  @order_sentences 3
  @own_plan ~r/^[\s,:]*(?:yo\b|quiero\b|voy\b|me\s|mientras\s+yo\b|prefiero\b|si\s+no\b|i\b|i'll\b|i’ll\b|i'm\b|i’m\b|i'd\b|i’d\b|let me\b|otherwise\b|meanwhile,?\s+i\b)/iu

  # r14 (A, F): «Thane, cubre la puerta. Aldric, ¿qué viste?» — a line opened
  # by another capitalised vocative is said to someone else (an NPC).
  @other_vocative ~r/^[\s«"“—-]*[¡¿]?\s*(?!(?:Luego|Después|Despues|Entonces|Mientras|Pero|Si|Bien|Vale|Ahora|Primero|Además|Así|Bueno|Sí|No|Por|Tranquilo|Tranquila|Then|And|But|Now|Okay|Ok|Well|Also|Meanwhile|First|So|Yes|If|Look|Listen|Please|Oye|Mira|Escucha)\b)(?-i:\p{Lu})\p{L}+\s*,/u
  # r15 D: «Mira,» is an NPC in an English table, not «mira» (look).
  @other_vocative_en ~r/^[\s«"“—-]*[¡¿]?\s*(?!(?:Luego|Después|Despues|Entonces|Mientras|Pero|Si|Bien|Vale|Ahora|Primero|Además|Así|Bueno|Sí|No|Por|Then|And|But|Now|Okay|Ok|Well|Also|Meanwhile|First|So|Yes|If|Look|Listen|Please)\b)(?-i:\p{Lu})\p{L}+\s*,/u

  # «Voy a dejarla en el cuenco, pero tenéis que cubrirme» is still a request.
  @asks_listener ~r/\b(?:tenéis|tienes|podéis|puedes|necesito que|quiero que|os|vosotros|vosotras|tú|you|you're|you’re|your)\b/iu
  defp asks_listener?(rest) do
    [sentence] = Regex.run(@sentence, rest)
    Regex.match?(@asks_listener, sentence)
  end

  defp other_vocative,
    do: if(Dragonex.I18n.locale() == :en, do: @other_vocative_en, else: @other_vocative)

  defp words_after(rest), do: words_after(rest, @order_sentences)

  defp words_after(rest, left) do
    [first] = Regex.run(@sentence, rest)
    tail = binary_part(rest, byte_size(first), byte_size(rest) - byte_size(first))

    cond do
      left <= 1 or String.trim(tail) == "" -> first
      # A closing quote after words ends the line (a bare opening " does not).
      Regex.match?(~r/[\p{L}\p{N}][^\p{L}\p{N}]*[»"”]$/u, String.trim_trailing(first)) -> first
      Regex.match?(@own_plan, tail) and not asks_listener?(tail) -> first
      Regex.match?(other_vocative(), tail) -> first
      true -> first <> words_after(tail, left - 1)
    end
  end

  defp addressing_regexes(names) do
    names = Enum.sort_by(names, &(-String.length(&1)))
    alt = Enum.map_join(names, "|", &Regex.escape/1)

    group =
      "(?:#{alt})(?:\\s*(?:,|\\by\\b|\\be\\b|\\band\\b|&)\\s*(?:(?:a|to)\\s+)?(?:#{alt}))*"

    vocative =
      Regex.compile!(
        "(?:^|[.!?…;]\\s+|[«\"“—-]\\s*|,\\s+(?:and|y)\\s+)[¡¿]?\\s*(#{group})\\s*[,:!]",
        "iu"
      )

    said_to = Regex.compile!("\\b(?:a|to)\\s+(#{group})\\s*[:,]?\\s*[«\"“—]", "iu")

    # r11 A #169, B #285, C #54: a speech or attention verb aimed at the
    # companions, then their quoted line («Le digo a Lyra en voz baja:
    # «…»», «Miro a Thane y a Vex. «Cubridme…»», "glances at Lyra.
    # \"Keep watching…\""). The gap holds no other capitalised name, so a
    # line said to an NPC after glancing at a companion is not theirs
    # (case-sensitive: under `i`, \\p{Lu} matches lowercase too).
    directed =
      Regex.compile!(
        "\\b(?:#{@directed_es}|#{@directed_en})\\s+(#{group})(?-i:[^«\"“—\\p{Lu}]){0,60}?[«\"“—]",
        "iu"
      )

    # r11 E #132, «le pido a Thane que vigile»: a reported request.
    requested =
      Regex.compile!(
        "\\b(?:(?:le|les)\\s+)?(?:pido|pide|digo|dice|ordeno|ordena|indico|indica)\\s+a\\s+(#{group})\\s+que\\b" <>
          "|\\b(?:ask|asks|tell|tells|order|orders|signal|signals|urge|urges)\\s+(#{group})\\s+to\\s+\\p{L}",
        "iu"
      )

    [{vocative, :group}, {said_to, :group}, {directed, :match}, {requested, :match}]
  end

  # `{group_at, group_len, rest_at}` for every addressing match, by position.
  defp scan(regexes, text) do
    regexes
    |> Enum.flat_map(fn {regex, rest_from} ->
      regex
      |> Regex.scan(text, return: :index)
      |> Enum.map(fn [{start, whole} | groups] ->
        {at, len} = Enum.find(groups, fn {at, _} -> at >= 0 end)
        # :match rests on the match's last character (the opening quote,
        # or the verb after «que» / "to"), measured in bytes.
        rest_at =
          if rest_from == :group,
            do: at + len,
            else: start + whole - byte_size(String.last(binary_part(text, start, whole)))

        {at, len, rest_at}
      end)
    end)
    |> Enum.uniq_by(fn {at, len, _} -> {at, len} end)
    |> Enum.sort()
  end

  # The addressed words: up to the first sentence end or closing quote.
  defp question?(rest) do
    segment =
      rest
      |> String.replace(~r/^[\s,:!«"“—-]+/u, "")
      |> then(&(Regex.run(~r/^[^.!?…»"”]*[.!?…»"”]?/u, &1) |> List.first() || ""))

    String.starts_with?(segment, "¿") or String.ends_with?(segment, "?")
  end

  # The names of a vocative group, in the order written.
  defp names_in(group_text, names) do
    names
    |> Enum.flat_map(fn name ->
      case Regex.run(~r/(?<![\p{L}])#{Regex.escape(name)}(?![\p{L}])/iu, group_text,
             return: :index
           ) do
        [{at, _}] -> [{at, name}]
        _ -> []
      end
    end)
    |> Enum.sort()
    |> Enum.map(&elem(&1, 1))
  end

  defp combat_boundary?(%{type: :system, payload: payload}) do
    case field(payload, :note) do
      note when is_binary(note) -> String.starts_with?(String.trim_leading(note), "⚔")
      _ -> false
    end
  end

  defp combat_boundary?(_), do: false

  defp main_turn?(%{type: :turn, payload: payload}) do
    field(payload, :kind) in [nil, :start, "start"] and
      field(payload, :turn_kind) not in [:reaction, "reaction"]
  end

  defp main_turn?(_), do: false

  defp field(payload, key) when is_map(payload),
    do: Map.get(payload, key) || Map.get(payload, Atom.to_string(key))

  defp field(_, _), do: nil
end
