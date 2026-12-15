defmodule Dragonex.SpeechEcho do
  @moduledoc """
  Detects repeated public speech inside one actor's turn, so views can show it
  once without deleting or rewriting the durable events.

  Two sources produce echoes:

    * A manual turn publishes the human `:action` and, after its tools, the
      same literal words as a `:narration` tagged `human_declaration`.
      The action is then "voiced": a view can show it in its own position and
      drop the later copy.
    * A structured run publishes intermediate speech (`narrate`) and then a
      `final_result` that copies it, contains it, is contained by it or barely
      rewords it. Only these shapes are folded; a paraphrase or a continuation
      that adds new outcomes keeps both lines.

  The rules apply only within the same actor and non-nil `turn_id`; distinct
  completed narrations are kept unless they are exact copies. When one text
  contains the other the longer stays; otherwise the later stays, because it
  was written after the tool results.

  Pure and deterministic: no DB, World or model access.
  """

  @near_duplicate 0.6
  @min_contained_words 4
  @min_restating_stems 8
  @restating_share 0.65

  @type result :: %{hidden: MapSet.t(integer()), voiced: MapSet.t(integer())}

  @doc "Seqs to hide and the seqs of `:action` events whose voice was published."
  @spec analyze([map()]) :: result()
  def analyze(events) when is_list(events) do
    init = %{hidden: MapSet.new(), voiced: MapSet.new(), actions: %{}, last: %{}}

    events
    |> Enum.reduce(init, &step/2)
    |> Map.take([:hidden, :voiced])
  end

  defp step(%{type: :action, seq: seq, actor: actor, payload: p}, acc) do
    case key(actor, p) do
      nil ->
        acc

      key ->
        update_in(
          acc.actions,
          &Map.update(&1, key, [{seq, norm(p)}], fn l -> [{seq, norm(p)} | l] end)
        )
    end
  end

  defp step(%{type: :narration, seq: seq, actor: actor, payload: p}, acc) do
    case key(actor, p) do
      nil ->
        acc

      key ->
        if field(p, "kind") in ["human_declaration", :human_declaration],
          do: human_voice(acc, key, seq, norm(p)),
          else: speech(acc, key, seq, p)
    end
  end

  defp step(_event, acc), do: acc

  defp human_voice(acc, _key, _seq, ""), do: acc

  defp human_voice(acc, key, seq, text) do
    case Enum.find(Map.get(acc.actions, key, []), fn {_seq, action} -> action == text end) do
      {action_seq, _} ->
        %{acc | hidden: MapSet.put(acc.hidden, seq), voiced: MapSet.put(acc.voiced, action_seq)}

      nil ->
        acc
    end
  end

  defp speech(acc, key, seq, payload) do
    cur = %{seq: seq, text: norm(payload), complete: field(payload, "complete") == true}

    cond do
      cur.text == "" ->
        acc

      prev = Map.get(acc.last, key) ->
        case echo(prev, cur) do
          :hide_prev -> hide(acc, prev.seq) |> remember(key, cur)
          :hide_cur -> hide(acc, cur.seq) |> remember(key, %{prev | complete: cur.complete})
          :distinct -> remember(acc, key, cur)
        end

      true ->
        remember(acc, key, cur)
    end
  end

  defp echo(%{text: same}, %{text: same}), do: :hide_prev
  defp echo(%{complete: true}, _cur), do: :distinct

  defp echo(prev, cur) do
    cond do
      contains?(cur.text, prev.text) -> :hide_prev
      contains?(prev.text, cur.text) -> :hide_cur
      similarity(prev.text, cur.text) >= @near_duplicate -> :hide_prev
      true -> :distinct
    end
  end

  @doc """
  Drops the sentences of `text` that restate one of the `sources` texts (r10:
  the DM re-narrated a consequence already on the table in ~15 of 32 beats, 5
  almost literally, often merging two of its sentences into one). A sentence
  goes when its stems overlap one source sentence at Jaccard >= #{@near_duplicate},
  or when it has at least #{@min_restating_stems} stems and #{trunc(@restating_share * 100)}% of
  them come from a single source text. Short sentences stay; when every
  sentence would go, the text is kept whole: an empty beat is worse than an echo.
  """
  @spec drop_echoed_sentences(String.t(), [String.t()]) :: String.t()
  def drop_echoed_sentences(text, sources) when is_binary(text) and is_list(sources) do
    {sentences, kept} = echo_split(text, sources)
    if kept == sentences or kept == [], do: text, else: Enum.join(kept, " ")
  end

  @doc """
  r14 D: every sentence of `text` restates `sources` (published as a whole
  duplicate beat, since dropping all of it would leave nothing).
  """
  @spec fully_echoed?(String.t(), [String.t()]) :: boolean()
  def fully_echoed?(text, sources) when is_binary(text) and is_list(sources) do
    {sentences, kept} = echo_split(text, sources)
    sentences != [] and kept == []
  end

  def fully_echoed?(_text, _sources), do: false

  defp echo_split(text, sources) do
    named = names_in_sources(sources)

    sources =
      for source <- sources, is_binary(source), source != "" do
        sentences = Enum.map(split_sentences(source), &sentence_stems/1)
        {sentences, Enum.reduce(sentences, MapSet.new(), &MapSet.union/2)}
      end

    sentences = split_sentences(text)

    flagged =
      Enum.map(sentences, fn sentence ->
        stems = sentence_stems(sentence)

        # The size gate counts every long word; only the comparison ignores
        # function words (r15).
        {sentence,
         MapSet.size(sentence_stems(sentence, :all)) >= @min_contained_words and
           not names_someone_new?(sentence, named) and
           Enum.any?(sources, &restates?(stems, &1))}
      end)

    kept = flagged |> keep_antecedents() |> Enum.reject(&elem(&1, 1)) |> Enum.map(&elem(&1, 0))
    {sentences, kept}
  end

  # r11 F #321: «El hacha… se hunde en el cuerpo de Lyra, que no se
  # levanta» was dropped as a restatement of Vex's death the beat before.
  # A sentence naming someone the sources never name is news, not an echo.
  @name_word ~r/(?<=[\s,;(])\p{Lu}[\p{L}'’-]+/u

  defp names_in_sources(sources) do
    sources
    |> Enum.filter(&is_binary/1)
    |> Enum.join(" ")
    |> String.downcase()
  end

  defp names_someone_new?(sentence, sources_text) do
    @name_word
    |> Regex.scan(sentence)
    |> List.flatten()
    |> Enum.any?(fn name ->
      not String.contains?(sources_text, String.downcase(name))
    end)
  end

  # r10 19547 #87: dropping «…la silueta de Aldric inclina la cabeza…» left
  # «Sus labios se mueven…» with no one to belong to. A kept sentence that
  # opens on a pronoun keeps the sentence before it.
  # r13 C #317: «La piedra de esa pared vibra…» lost the Perception result it
  # pointed back to; a demonstrative in its first words also needs one.
  @anaphora ~r/^\W*(?:su|sus|él|ella|ellos|ellas|este|esta|estos|estas|esto|eso|allí|ahí|his|her|its|their|they|he|she|it|this|these|those|then)\b|^\W*(?:[\p{L}'’-]+\s+){1,4}(?:ese|esa|esos|esas|aquel|aquella|aquellos|aquellas|that|those)\b/iu

  defp keep_antecedents(flagged) do
    flagged
    |> Enum.reverse()
    |> Enum.reduce({[], false}, fn {sentence, drop?}, {acc, needs_antecedent?} ->
      drop? = drop? and not needs_antecedent?
      {[{sentence, drop?} | acc], not drop? and Regex.match?(@anaphora, sentence)}
    end)
    |> elem(0)
  end

  defp restates?(stems, {source_sentences, source_all}) do
    size = MapSet.size(stems)

    (size >= @min_restating_stems and
       MapSet.size(MapSet.intersection(stems, source_all)) / size >= @restating_share) or
      Enum.any?(source_sentences, &(jaccard(stems, &1) >= @near_duplicate))
  end

  defp jaccard(a, b) do
    union = MapSet.size(MapSet.union(a, b))
    if union == 0, do: 0.0, else: MapSet.size(MapSet.intersection(a, b)) / union
  end

  defp split_sentences(text) do
    text
    |> String.trim()
    |> String.split(~r/(?<=[.!?…])["»”]?\K\s+/u, trim: true)
  end

  defp sentence_stems(sentence), do: stems(norm(%{"text" => sentence}))

  defp sentence_stems(sentence, :all) do
    for w <- String.split(norm(%{"text" => sentence})),
        String.length(w) >= 4,
        into: MapSet.new(),
        do: String.slice(w, 0, 5)
  end

  defp hide(acc, seq), do: %{acc | hidden: MapSet.put(acc.hidden, seq)}
  defp remember(acc, key, cur), do: %{acc | last: Map.put(acc.last, key, cur)}

  defp key(actor, p) do
    case field(p, "turn_id") do
      id when is_binary(id) and id != "" and is_binary(actor) -> {actor, id}
      _ -> nil
    end
  end

  # Word-bounded containment of a text with enough words to be a real echo.
  defp contains?(long, short) do
    length(String.split(short)) >= @min_contained_words and
      String.contains?(" " <> long <> " ", " " <> short <> " ")
  end

  # Jaccard over 5-letter stems of the words with 4+ letters. Real near-copies
  # score 0.73–0.88; paraphrases and continuations stay at or below 0.33.
  defp similarity(a, b) do
    {wa, wb} = {stems(a), stems(b)}
    union = MapSet.size(MapSet.union(wa, wb))
    if union == 0, do: 0.0, else: MapSet.size(MapSet.intersection(wa, wb)) / union
  end

  # r15 A #226, C #334: «tras», «como», «algo», «hacia» counted as shared
  # content, so a sentence with a new outcome passed for an echo.
  @function_words ~w(tras como algo hacia desde entre sobre bajo para pero porque cuando donde
                     mientras aunque luego ahora todo toda todos todas otro otra otros otras esta este
                     estos estas esos esas aquel aquella sigue siguen queda quedan solo sola cada
                     with from into onto over under that this these those there their them they
                     then when where while still some something what which have been were
                     about after before again just only also even more most such than very)
  @doc """
  Share of `source`'s content stems that `text` keeps (1.0 for an empty
  source). r16 E #12: a free-text answer unpublished, then a final_result
  that only summarised it.
  """
  @spec coverage(String.t(), String.t()) :: float()
  def coverage(source, text) when is_binary(source) and is_binary(text) do
    from = stems(norm(%{"text" => source}))
    kept = stems(norm(%{"text" => text}))

    if MapSet.size(from) == 0,
      do: 1.0,
      else: MapSet.size(MapSet.intersection(from, kept)) / MapSet.size(from)
  end

  defp stems(text) do
    for w <- String.split(text),
        String.length(w) >= 4,
        w not in @function_words,
        into: MapSet.new(),
        do: String.slice(w, 0, 5)
  end

  defp norm(payload) do
    case field(payload, "text") do
      text when is_binary(text) ->
        text
        |> String.downcase()
        |> :unicode.characters_to_nfd_binary()
        |> String.replace(~r/\p{Mn}/u, "")
        |> String.replace(~r/[^\p{L}\p{N}\s]+/u, " ")
        |> String.split()
        |> Enum.join(" ")

      _ ->
        ""
    end
  end

  # Persisted payloads have string keys; a payload built in-process has atoms.
  @atom_keys %{"text" => :text, "turn_id" => :turn_id, "kind" => :kind, "complete" => :complete}

  defp field(p, key) when is_map(p), do: Map.get(p, key, Map.get(p, Map.fetch!(@atom_keys, key)))
  defp field(_, _), do: nil
end
