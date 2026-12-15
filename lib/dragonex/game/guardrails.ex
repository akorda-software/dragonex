defmodule Dragonex.Game.Guardrails do
  @moduledoc """
  Prompt-quality guardrails for the DM and AI PC agents.

  These are pure heuristics over the event timeline + the world: they detect
  stalls, puppeting, repetition, language drift and unspawned hostiles, and
  stitch a corrective nudge onto a beat's instruction text. They never touch the
  GenServer state — they take a `game_id` (and sometimes the `World`) and return
  either a boolean or a (possibly unchanged) instruction string.

  Extracted from `Dragonex.Game` so the turn-loop process stays focused on
  orchestration; this is the single biggest cohesive block that had zero coupling
  with the GenServer mechanics.
  """

  use Gettext, backend: Dragonex.Gettext

  require Logger

  alias Dragonex.{Games, World}

  # ===========================================================================
  # Public API — called from `Dragonex.Game.advance/1` while building a beat's
  # instruction. Each `with_*` decorator returns the (possibly amended) base
  # instruction; each `*_limbo?` predicate returns a boolean.
  # ===========================================================================

  @doc """
  Whether the table's latest declaration is a question still waiting for the
  world's answer: the forced advance must answer it, not spawn (r9).
  """
  @spec awaiting_answer?([map()], map()) :: boolean()
  def awaiting_answer?(events, _state) when is_list(events) do
    events
    |> Enum.reverse()
    |> Enum.find(&(&1.type == :action and &1.actor not in ["dm", "system"]))
    |> case do
      %{payload: payload} ->
        text = (is_map(payload) && (payload[:text] || payload["text"])) || ""
        String.contains?(text, ["?", "¿"])

      _ ->
        false
    end
  end

  @doc "True when combate recently ended but the timeline hasn't moved past it."
  @spec post_combat_limbo?(term()) :: boolean()
  def post_combat_limbo?(events) when is_list(events), do: post_combat_limbo_from(events)

  def post_combat_limbo?(game_id) do
    events = Games.recent_events(game_id, 12)
    post_combat_limbo_from(events)
  end

  defp post_combat_limbo_from(events) do
    events = Enum.take(events, -12)

    # Find the index of the most recent "El combate termina" system event.
    end_idx =
      events
      |> Enum.with_index()
      |> Enum.find_value(fn {e, idx} ->
        if e.type == :system and combat_end_note?(e.payload), do: idx
      end)

    if end_idx do
      # Count narrations + actions AFTER the combate-end marker. If 0 or just
      # the immediate aftermath, we're in limbo. Allow up to 3 narrations
      # (the post-combate reactions of each PC) before declaring the limbo
      # over — by then the DM should have moved on.
      events_after = Enum.drop(events, end_idx + 1)

      narrations_after =
        Enum.count(events_after, fn e -> e.type in [:narration, :action] end)

      # Also check that no scene-setting tool ran after the combate ended.
      scene_moved? =
        Enum.any?(events_after, fn e ->
          e.type == :system and (e.payload["note"] || "") =~ scene_moved_pattern(locale())
        end)

      # r10 B #82/#88, E #122/#128: the warning fired on two DM turns in a
      # row. Only the first DM turn after the end hears it.
      dm_turns_after =
        Enum.count(events_after, fn e ->
          e.type == :turn and e.actor == "dm" and e.payload["kind"] in ["start", :start]
        end)

      narrations_after <= 4 and dm_turns_after <= 1 and not scene_moved?
    else
      false
    end
  end

  defp combat_end_note?(%{"note" => note}) when is_binary(note),
    do: combat_end_note?(locale(), note)

  defp combat_end_note?(_), do: false

  defp combat_end_note?(:en, note) do
    # Compare against the same msgid `Game.Combat` uses to write the note, so
    # the detector follows whatever the catalog says ("⚔ Combat ends.").
    marker =
      dgettext("engine", "⚔ El combate termina.")
      |> String.trim_leading("⚔")
      |> String.trim()
      |> String.trim_trailing(".")
      |> String.downcase()

    (marker != "" and String.contains?(String.downcase(note), marker)) or
      note =~ ~r/\bcombat (?:ends|is over|has ended)\b/i
  end

  defp combat_end_note?(_es, note),
    do: note =~ "El combate termina" or note =~ "combate termina"

  defp scene_moved_pattern(:en), do: ~r/scene changed|set_scene/i
  defp scene_moved_pattern(_es), do: ~r/escena cambiada|set_scene/i

  # Detection heuristics follow the game's language (`games.locale`), which the
  # Game process and its beats carry as the per-process locale.
  defp locale, do: Dragonex.I18n.locale()

  # ---------------------------------------------------------------------------
  # Bug #4 — the DM sometimes narrates a PC acting on its behalf ("*Lyra
  # desenvaina y ataca*"). Rule 14 forbids this but the model still leaks.
  # Persist path now DROPS those clauses (`Text.strip_puppet_clauses`).
  # The detector still drives a next-beat reminder for leaks the strip misses
  # (e.g. mid-clause puppets). Passive state ("Lyra cae herida") is not a hit.
  @doc """
  True when `text` describes a PC performing a proactive action (rule 14 leak).
  Pure helper so unit tests can pin the detector without a live Game.
  """
  @spec dm_narration_puppets_pc?(String.t(), [String.t()]) :: boolean()
  @spec dm_narration_puppets_pc?(String.t(), [String.t()], [String.t()]) :: boolean()
  def dm_narration_puppets_pc?(text, pc_names, character_names \\ []),
    do: Dragonex.Text.dm_puppets_pc?(text, pc_names, character_names)

  @spec with_dm_no_puppet_nudge(term(), World.t(), String.t()) :: String.t()
  def with_dm_no_puppet_nudge(source, world, base_instruction) do
    events = events_of(source, 20)

    if dm_puppeted_a_pc?(events, world) do
      Logger.info("dragonex DM narrated a PC acting — reinforcing rule 14")
      dm_no_puppet_nudge() <> "\n\n" <> base_instruction
    else
      base_instruction
    end
  end

  defp dm_puppeted_a_pc?(events, %World{} = world) do
    # Include downed PCs: the DM must not puppet a fallen ally either.
    pc_names = pc_names(world)

    if pc_names == [] do
      false
    else
      case last_dm_narration(events) do
        nil -> false
        text -> dm_narration_puppets_pc?(text, pc_names, Map.keys(world.characters))
      end
    end
  end

  # The DM's narration texts, most recent first. We sort by `seq` descending
  # explicitly (rather than relying on `recent_events`'s query order) so the
  # ordering is unambiguous regardless of how the query returns rows. Shared by
  # the anti-puppet check (needs the latest) and the anti-repeat check (needs
  # the last two).
  defp events_of(events, _n) when is_list(events), do: events
  defp events_of(game_id, n), do: Games.recent_events(game_id, n)

  defp dm_narration_texts(source) do
    source
    |> events_of(20)
    # A consequence is the resolver's account of a player's declared action,
    # not the DM's prose: rule 14 and anti-repeat misread it (r10 B, E).
    |> Enum.filter(fn e ->
      e.type == :narration and e.actor == "dm" and
        e.payload["kind"] not in ["opening", :opening, "consequence", :consequence]
    end)
    |> Enum.sort_by(& &1.seq, :desc)
    |> Enum.map(fn e -> e.payload["text"] || "" end)
    |> Enum.reject(&(&1 == ""))
  end

  defp last_dm_narration(source), do: List.first(dm_narration_texts(source))

  defp pc_names(%World{characters: chars}) do
    chars
    |> Enum.filter(fn {_, c} -> c.side == "pc" end)
    |> Enum.map(&elem(&1, 0))
  end

  defp dm_no_puppet_nudge do
    dgettext(
      "prompts",
      "⚠️ REGLA 14 — RECORDATORIO URGENTE ⚠️ En tu ÚLTIMA narración describiste a un " <>
        "personaje jugador (PC) HACIENDO algo: atacar, moverse, conjurar, tensar el arco, " <>
        "hablar, desenvainar… ESTÁ PROHIBIDO. Ejemplos PROHIBIDOS: «Lyra conjura firebolt», " <>
        "«Vex tensa su arco», «Vex aprovecha y dispara», «Rhogar se lanza al ataque». " <>
        "Ellos actúan SOLO en SU turno. Tú describes el mundo, monstruos, PNJ y consecuencias " <>
        "de lo que YA ocurrió. Si un PC aún no ha actuado, ESPERA — no rellenes su comportamiento."
    )
  end

  # DM anti-repeat: when the DM reuses nearly the same line ("se desvanece en
  # una nube de humo sulfúrico" x N) it reads as a broken record. We compare the
  # last two DM narrations and, on a near-duplicate (Jaccard >= 0.7), force a
  # freshly-worded description this turn. Mirrors the PC anti-loop, but pitched
  # for narration variety rather than forcing a different action.
  @dm_repeat_threshold 0.7
  @pc_stopwords MapSet.new(
                  ~w(el la los las un una unos unas de del a al en y o u que se su sus es son por para con sin como mas pero si no ya yo tu él me te le nos os les esto eso aque mi tu sus nuestrouestra al acabo apenas cuando donde mientras tras etecera)
                )
  @pc_stopwords_en MapSet.new(
                     ~w(the a an of to in on at by for with without from into and or but if so as is are was were be been am do does did not no yes it its i me my you your he him his she her we us our they them their this that these those there here then than when while what which who just also)
                   )

  @spec with_dm_anti_repeat(term(), String.t()) :: String.t()
  def with_dm_anti_repeat(source, base_instruction, opts \\ []) do
    texts = dm_narration_texts(source)

    case texts do
      [a, b | _] when is_binary(a) and is_binary(b) ->
        cond do
          text_similarity(a, b) >= @dm_repeat_threshold ->
            Logger.info("dragonex DM repeating narration — enforcing variety")
            dm_anti_repeat_nudge(a, base_instruction, Keyword.get(opts, :context, :scene))

          (phrase = repeated_phrase(texts)) != nil ->
            Logger.info("dragonex DM repeating a phrase #{inspect(phrase)} — enforcing variety")
            dm_phrase_nudge(phrase, base_instruction)

          (motifs =
             repeated_motifs(texts, followed_words(source, texts, Keyword.get(opts, :world)))) !=
              [] ->
            Logger.info("dragonex DM reusing motifs #{inspect(motifs)} — enforcing variety")
            dm_motif_nudge(motifs, base_instruction)

          true ->
            base_instruction
        end

      _ ->
        base_instruction
    end
  end

  # r12 C #213/#220, #296/#302: whole sentences copied into later beats whose
  # other lines differ, so the whole-text similarity never saw them. A run of
  # @phrase_min words of the latest narration already written in one of the
  # previous ones is a repeated phrase.
  @phrase_min 8
  @phrase_window 6

  @doc """
  The longest run of at least #{@phrase_min} words that the latest DM
  narration (first in `texts`) copies from one of the previous narrations of
  the window, in the latest narration's own spelling; `nil` if none.
  """
  @spec repeated_phrase([String.t()]) :: String.t() | nil
  def repeated_phrase([latest | earlier]) when is_binary(latest) do
    words = normalize_words(latest)

    shown =
      latest |> String.replace(~r/[^\p{L}\p{N}\s]/u, " ") |> String.split(~r/\s+/u, trim: true)

    earlier_grams =
      earlier
      |> Enum.take(@phrase_window - 1)
      |> Enum.flat_map(&(&1 |> normalize_words() |> Enum.chunk_every(@phrase_min, 1, :discard)))
      |> MapSet.new()

    runs =
      words
      |> Enum.chunk_every(@phrase_min, 1, :discard)
      |> Enum.with_index()
      |> Enum.filter(fn {gram, _} -> MapSet.member?(earlier_grams, gram) end)
      |> Enum.map(&elem(&1, 1))
      |> Enum.chunk_while(
        [],
        fn
          i, [] -> {:cont, [i]}
          i, [prev | _] = acc when i == prev + 1 -> {:cont, [i | acc]}
          i, acc -> {:cont, Enum.reverse(acc), [i]}
        end,
        fn
          [] -> {:cont, []}
          acc -> {:cont, Enum.reverse(acc), []}
        end
      )

    # A run of function words («it was there and they were with them») is
    # not an image the DM is repeating.
    runs =
      Enum.filter(runs, fn [first | _] = run ->
        words
        |> Enum.slice(first, length(run) + @phrase_min - 1)
        |> Enum.join(" ")
        |> content_words()
        |> length() >= 4
      end)

    case Enum.max_by(runs, &length/1, fn -> nil end) do
      nil ->
        nil

      [first | _] = run when length(shown) == length(words) ->
        shown |> Enum.slice(first, length(run) + @phrase_min - 1) |> Enum.join(" ")

      [first | _] = run ->
        words |> Enum.slice(first, length(run) + @phrase_min - 1) |> Enum.join(" ")
    end
  end

  def repeated_phrase(_), do: nil

  defp dm_phrase_nudge(phrase, base) do
    dgettext(
      "prompts",
      "⚠️ FRASE REPETIDA ⚠️ Ya escribiste «%{phrase}» en una narración anterior y acabas de repetirla. " <>
        "No vuelvas a usarla ni a parafrasearla: narra solo lo que cambia ahora.",
      phrase: phrase
    ) <> "\n\n" <> base
  end

  # Motif repetition: whole narrations differ, yet one image keeps coming back
  # ("la luz del atardecer se apaga" in 5 of 9 lines). A pair of adjacent
  # content words that recurs in @motif_min of the last @motif_window DM
  # narrations is a spent motif.
  @motif_window 6
  @motif_min 3
  @motif_stopwords MapSet.new(
                     ~w(lo ha han hay he muy casi poco algo otro otra otros otras este esta estos estas ese esa sobre entre hacia desde hasta todo toda todos todas cada vez aun mismo misma solo sola tan tanto ante bajo segun aqui alli ahi ahora luego nuevo nueva has had have has its into onto over under some any very more most still once again each every only own same other another about)
                   )

  @doc """
  Content-word pairs that recur across the recent DM narrations (most recent
  first). Pairs touching a `followed` word are not spent motifs: r8 tavern
  banned «guardia sable» and «huella barro», the very clues the player chased.
  """
  @spec repeated_motifs([String.t()], MapSet.t()) :: [String.t()]
  def repeated_motifs(texts, followed \\ MapSet.new()) do
    texts
    |> Enum.take(@motif_window)
    |> Enum.flat_map(&(&1 |> content_words() |> bigrams()))
    |> Enum.frequencies()
    # r10 F: «huellas norte» came back in 10 lines and was never flagged
    # because the player kept saying it. A followed pair is a motif once the
    # DM has said it in five of the six lines of the window.
    |> Enum.filter(fn {pair, n} ->
      followed? = pair |> String.split(" ") |> Enum.any?(&MapSet.member?(followed, &1))
      n >= if(followed?, do: @motif_min + 2, else: @motif_min)
    end)
    |> Enum.sort_by(fn {pair, n} -> {-n, pair} end)
    |> Enum.take(3)
    |> Enum.map(&elem(&1, 0))
  end

  # Words the table is following: proper names in the narration (an NPC, a
  # place) and what the human said in their last two declarations.
  # r10 B, F: the warning banned «gray wolf», «escamas grises» and «north
  # stakes» — the names of the creatures in play and the scene's own places.
  defp followed_words(source, texts, %World{} = world) do
    creatures =
      for {name, c} <- world.characters,
          c.side != "pc",
          word <- normalize_words(name <> " " <> to_string(Dragonex.Monsters.kind_of(c))),
          do: word

    # r12 C, F: the scene refresh copies the DM's own sensory images into
    # `world.scene` («flores marchitas» ×16, «piedras partidas» ×17), so only
    # its heading (where the table is) and proper names are followed, not the
    # whole description.
    scene = scene_heading(world.scene || "") ++ proper_names([world.scene || ""])

    MapSet.union(followed_words(source, texts, nil), MapSet.new(creatures ++ scene))
  end

  defp followed_words(source, texts, _world) do
    declared =
      source
      |> events_of(20)
      |> Enum.filter(&(&1.type == :action))
      |> Enum.sort_by(& &1.seq, :desc)
      |> Enum.take(2)
      |> Enum.flat_map(&content_words(&1.payload["text"] || ""))

    names = texts |> Enum.take(@motif_window) |> proper_names()

    MapSet.new(declared ++ names)
  end

  defp scene_heading(scene) do
    scene
    |> String.split(~r/[.,;!?\n]/u, parts: 2)
    |> hd()
    |> normalize_words()
    |> Enum.take(10)
  end

  # Capitalised words that do not open a sentence: names of places and people.
  defp proper_names(texts) do
    texts
    |> Enum.flat_map(&Regex.scan(~r/(?<=[\p{L}\p{N},;:]\s)\p{Lu}[\p{L}\p{M}]+/u, &1))
    |> Enum.flat_map(fn [word] -> normalize_words(word) end)
  end

  defp bigrams(words) do
    words
    |> Enum.chunk_every(2, 1, :discard)
    |> Enum.map(&Enum.join(&1, " "))
    |> Enum.uniq()
  end

  defp content_words(text) do
    stopwords = if locale() == :en, do: @pc_stopwords_en, else: @pc_stopwords

    text
    |> normalize_words()
    |> Enum.reject(
      &(String.length(&1) < 3 or MapSet.member?(stopwords, &1) or
          MapSet.member?(@motif_stopwords, &1))
    )
  end

  defp dm_motif_nudge(motifs, base) do
    dgettext(
      "prompts",
      "⚠️ MOTIVOS GASTADOS ⚠️ Ya has usado varias veces estas imágenes: %{motifs}. " <>
        "Si una anuncia algo, págalo ahora. Un sonido o una pista se pagan revelando qué es o de dónde viene " <>
        "(un rastro, una causa, un PNJ que responde), no creando criaturas. Una amenaza anunciada (un ataque, " <>
        "una criatura que se acerca o vigila) se paga haciéndola presente con spawn_monster e iniciativa, o con " <>
        "un desenlace explícito (huye, habla, se retira) registrado como hecho. Si solo era " <>
        "ambiente, no la repitas. Haz avanzar la escena con un hecho nuevo y concreto.",
      motifs: Enum.map_join(motifs, ", ", &"«#{&1}»")
    ) <> "\n\n" <> base
  end

  defp dm_anti_repeat_nudge(last_text, base, :conversation) do
    snippet = String.slice(String.trim(last_text), 0, 120)

    dgettext(
      "prompts",
      "⚠️ EVITA REPETIRTE ⚠️ Tu narración anterior fue prácticamente: «%{snippet}». " <>
        "No rellenes el cierre con otro detalle sensorial, gesto PNJ o cambio de hora. " <>
        "Aporta solo una respuesta pendiente o una consecuencia concreta; si no la hay, " <>
        "deja abierta la decisión del jugador con una frase breve, sin recapitular.",
      snippet: snippet
    ) <> "\n\n" <> base
  end

  defp dm_anti_repeat_nudge(last_text, base, _context) do
    snippet = String.slice(String.trim(last_text), 0, 120)

    dgettext(
      "prompts",
      "⚠️ EVITA REPETIRTE ⚠️ Tu narración anterior fue prácticamente: «%{snippet}». " <>
        "NO reutilices esas mismas palabras ni esa misma imagen. En lugar de otro detalle " <>
        "de ambiente, aporta un hecho nuevo y concreto: una consecuencia, una reacción de " <>
        "un PNJ o criatura, o algo que se descubre. Varía el ritmo y el vocabulario. Sé breve.",
      snippet: snippet
    ) <> "\n\n" <> base
  end

  @doc """
  After the last die rolled, a DM turn started and published a narration: the
  epilogue of a dead party has been told.
  """
  @spec epilogue_told?([map()]) :: boolean()
  def epilogue_told?(events) do
    events = Enum.sort_by(events, & &1.seq)
    last_dice = events |> Enum.filter(&(&1.type == :dice)) |> List.last()
    after_dice = Enum.drop_while(events, &(last_dice && &1.seq <= last_dice.seq))

    after_dice
    |> Enum.drop_while(&(not (&1.type == :turn and &1.actor == "dm")))
    |> Enum.any?(&(&1.type == :narration and &1.actor == "dm"))
  end

  # Ghost combat v2: the DM narrates "aparece un esqueleto" / "se materializa un
  # demonio" but never calls spawn_monster, so no enemy exists in the World and
  # maybe_force_combat can't fire. The partida loops with the DM re-narrating
  # the appearance every turn. When the DM's last narration describes a hostile
  # appearing while we're in exploration with NO living enemies at all, we nudge
  # it to actually spawn the creature (the engine then forces initiative).
  #
  # Spanish narrates verb-first ("aparece un esqueleto"); English usually puts the
  # creature first ("a skeleton bursts in"), so :en checks both orders.
  @hostile_appear_verbs ~w(aparece aparecen materializa materializan irrumpe irrumpen surge surgen emerge emergen brota salen asoma asoman conjura invoca)
  @hostile_creatures ~w(goblin kobold bandit skeleton esqueleto wolf lobo orc orco hobgoblin ogre imp demonio diablillo diablo espinodemonio espinodemon trasgo draco dragon no-muerto muerto-viviente zombi zombie criatura monstruo bestia engendro siervo esbirro aberracion aberración elemental gargola gárgola licantropo licántropo vampiro espectro fantasma wraith)

  @hostile_appear_verbs_en ~w(appear appears appeared appearing materialize materializes materialized materialise materialises materialised burst bursts emerge emerges emerged emerging erupt erupts surge surges crawl crawls sprout sprouts loom looms lunge lunges leap leaps summon summoned conjure conjures conjured)
  @hostile_creatures_en ~w(goblin goblins kobold kobolds bandit bandits skeleton skeletons wolf wolves orc orcs hobgoblin hobgoblins ogre ogres imp imps demon demons devil devils fiend fiends dragon dragons drake drakes undead zombie zombies ghoul ghouls creature creatures monster monsters beast beasts abomination abominations aberration aberrations elemental elementals gargoyle gargoyles werewolf werewolves vampire vampires specter specters spectre spectres ghost ghosts wraith wraiths spider spiders minion minions)

  @spec with_dm_unspawned_hostile_nudge(term(), World.t(), String.t()) :: String.t()
  def with_dm_unspawned_hostile_nudge(source, %World{phase: :exploration} = world, base) do
    # No living enemies at all → a narrated appearance is a ghost the DM forgot
    # to spawn.
    if not World.has_living_enemies?(world) do
      case last_dm_narration(source) do
        nil ->
          base

        text ->
          if narrates_hostile_appearing?(text, world) or narrates_hostile_shot?(text, world) do
            Logger.info(
              "dragonex DM narrated a hostile appearing without spawn_monster — nudging"
            )

            dm_spawn_nudge(base)
          else
            base
          end
      end
    else
      base
    end
  end

  def with_dm_unspawned_hostile_nudge(_source, _world, base), do: base

  @dead_words ~r/\b(?:dead|lies? still|lay still|lifeless|motionless|corpses?|carcass|slain|muert[oa]s?|yacen?|inm[oó]vil(?:es)?|cad[aá]ver(?:es)?|sin vida|abatid[oa]s?)\b/iu

  # Per sentence, and never about the dead: r8 fired on "The two skeletons lie
  # still at the foot of the steps" ("steps" was an appear verb).
  @negated_words ~r/\b(?:nothing|never|not|no one|nobody|nada|nadie|nunca|ning[uú]n[oa]?|sin rastro)\b/iu

  # r9 also fired on hearsay («knows nothing of creatures appearing») and on
  # the narration of a wolf that had been spawned and killed since.
  defp narrates_hostile_appearing?(text, world) do
    known = known_creature_words(world)

    text
    |> sentences()
    |> Enum.reject(&(Regex.match?(@dead_words, &1) or Regex.match?(@negated_words, &1)))
    |> Enum.reject(&names_known_creature?(&1, known))
    |> Enum.any?(&appearing_in?(locale(), &1))
  end

  defp known_creature_words(world) do
    for {name, c} <- world.characters,
        c.side != "pc",
        word <-
          String.split(
            String.downcase(name <> " " <> to_string(Dragonex.Monsters.kind_of(c))),
            ~r/[^\p{L}]+/u
          ),
        String.length(word) > 2,
        into: MapSet.new(),
        do: word
  end

  defp names_known_creature?(sentence, known) do
    sentence
    |> String.downcase()
    |> String.split(~r/[^\p{L}]+/u)
    |> Enum.any?(
      &(MapSet.member?(known, &1) or MapSet.member?(known, String.trim_trailing(&1, "s")))
    )
  end

  # An arrow or bolt hitting from nowhere with no enemy in the world: r8 had a
  # crossbow shooting Brakk from the reeds for six turns with no spawn. A shot
  # naming a PC as shooter, or at a practice target, is not hostile.
  @shot_es ~r/\b(?:flecha|saeta|virote|dardo|proyectil|venablo|jabalina)s?\b[^.!?]{0,60}\b(?:se clava|se hunde|impacta|alcanza|roza|silba|vuela|sale|atraviesa|rebota)|\b(?:dispara|disparan|recarga|recargan|apunta|apuntan)\b[^.!?]{0,40}\b(?:ballesta|arco|honda)/iu
  @shot_en ~r/\b(?:arrow|bolt|quarrel|dart|javelin)s?\b[^.!?]{0,60}\b(?:thuds?|strikes?|hits?|slams?|whistles?|flies|whips?|buries|sinks|grazes?|punches)\b|\b(?:reloads?|aims?|looses?|fires?)\b[^.!?]{0,40}\b(?:crossbow|bow|sling)/iu
  @practice_words ~r/\b(?:diana|blanco|espantap[aá]jaros|target|dummy|bullseye)\b/iu

  # r10 also fired on the corpse of a known bandit with a bolt in its chest
  # and on Lyra's own force darts: the same sentence filters as an appearance.
  defp narrates_hostile_shot?(text, world) do
    pcs = for {name, %{side: "pc"}} <- world.characters, do: String.downcase(name)
    shot = if locale() == :en, do: @shot_en, else: @shot_es
    known = known_creature_words(world)

    text
    |> sentences()
    |> Enum.reject(&(Regex.match?(@dead_words, &1) or Regex.match?(@negated_words, &1)))
    |> Enum.reject(&names_known_creature?(&1, known))
    |> Enum.any?(fn sentence ->
      lower = String.downcase(sentence)

      Regex.match?(shot, sentence) and not Regex.match?(@practice_words, sentence) and
        not Enum.any?(pcs, &shooter?(lower, &1))
    end)
  end

  # "Vex's arrow…", "la flecha de Vex", "Vex dispara…": the PC is the shooter.
  defp shooter?(lower, pc) do
    name = Regex.escape(pc)

    Regex.match?(
      ~r/\b#{name}(?:'s|’s)\s+(?:[\p{L}-]+\s+){0,2}(?:arrows?|bolts?|darts?|javelins?|shots?|missiles?)|\b(?:flechas?|saetas?|virotes?|dardos?|jabalinas?|disparos?|proyectiles?)\s+(?:[\p{L}-]+\s+){0,3}de\s+#{name}\b|\b#{name}\s+(?:dispara|recarga|apunta|suelta|tensa|fires|looses|aims|reloads|shoots)\b/u,
      lower
    )
  end

  defp sentences(text), do: Regex.split(~r/(?<=[.!?…])\s+/u, text)

  defp appearing_in?(:en, text) do
    verbs = @hostile_appear_verbs_en |> Enum.join("|")
    creatures = @hostile_creatures_en |> Enum.join("|")

    pattern =
      "\\b(?:#{verbs})\\b[^.!?]{0,40}\\b(?:#{creatures})\\b|" <>
        "\\b(?:#{creatures})\\b[^.!?]{0,40}\\b(?:#{verbs})\\b"

    case Regex.compile(pattern, "i") do
      {:ok, re} -> Regex.match?(re, text)
      {:error, _} -> false
    end
  end

  defp appearing_in?(_es, text) do
    verbs = @hostile_appear_verbs |> Enum.join("|")
    creatures = @hostile_creatures |> Enum.join("|")
    pattern = "(?:#{verbs})\\b[^.!?]{0,40}\\b(?:#{creatures})\\b"

    case Regex.compile(pattern, "i") do
      {:ok, re} -> Regex.match?(re, text)
      {:error, _} -> false
    end
  end

  defp dm_spawn_nudge(base) do
    dgettext(
      "prompts",
      "⚠️ HOSTIL SIN SPAWN ⚠️ En tu última narración describiste que un hostil aparece, " <>
        "pero NO existe en el mundo (no llamaste spawn_monster). ESTE TURNO DEBES materializarlo " <>
        "con spawn_monster(\"<kind>\", \"<nombre>\") — kinds disponibles: goblin, kobold, bandit, " <>
        "skeleton, wolf, orc, hobgoblin, ogre, giant_spider, training_dummy, archery_target — y el motor " <>
        "tirará iniciativa automáticamente. Si NO quieres combate real, NO narres que un hostil " <>
        "aparece: describe solo el entorno o un PNJ no hostil."
    ) <> "\n\n" <> base
  end

  # Language guard. DeepSeek-v4-flash occasionally drifts into English for a
  # whole paragraph even though the system prompt says "responde en castellano".
  # We flag it by counting clearly-English stopwords (the/and/was/were/…) that
  # don't occur in normal Spanish prose; on a hit we reinforce the language rule
  # for the next beat. Conservative list: every marker here is unambiguously
  # English (no false friends with common Spanish words).
  @english_markers MapSet.new(~w(
    the and was were has have had will would should could might must shall
    this that these those they them their theirs its our ours your yours
    been being into onto upon about against through during before after without
    himself herself itself ourselves yourselves themselves there here from with
  ))

  # The mirror list for English games: function words that are unambiguously
  # Spanish (no common English homograph such as "sin", "hay", "con" or "la").
  @spanish_markers MapSet.new(~w(
    los las del que para pero por una unos unas muy también porque cuando donde
    está están estaba estaban eran fue fueron sus nuestro nuestra nuestros hacia
    desde entre sobre aunque mientras esta este esto eso ese esa estos estas
    había hubo según
  ))

  @doc """
  Reinforce the game's language when the DM's last narration drifted away from
  it: English prose in a Spanish game, Spanish prose in an English game.
  """
  @spec with_dm_language_nudge(term(), String.t()) :: String.t()
  def with_dm_language_nudge(source, base) do
    locale = locale()

    case last_dm_narration(source) do
      nil ->
        base

      text ->
        if drifted?(locale, text) do
          log_language_drift(locale)
          dm_language_nudge(locale, base)
        else
          base
        end
    end
  end

  @doc "Historical name of `with_dm_language_nudge/2` (Spanish games guard against English)."
  @spec with_dm_spanish_nudge(term(), String.t()) :: String.t()
  def with_dm_spanish_nudge(source, base), do: with_dm_language_nudge(source, base)

  defp log_language_drift(:en),
    do: Logger.info("dragonex DM drifted into Spanish — enforcing English")

  defp log_language_drift(_es),
    do: Logger.info("dragonex DM drifted into English — enforcing Spanish")

  defp drifted?(:en, text), do: looks_spanish?(text)
  defp drifted?(_es, text), do: looks_english?(text)

  defp dm_language_nudge(:en, base) do
    dgettext(
      "prompts",
      "⚠️ IDIOMA ⚠️ Tu última narración contenía frases en CASTELLANO. " <>
        "DEBES narrar, describir y dialogar EXCLUSIVAMENTE en INGLÉS. " <>
        "Reescribe cualquier término, descripción o línea de diálogo en inglés. " <>
        "El castellano SOLO está permitido para nombres propios de lugares o personas que la biblia " <>
        "defina explícitamente en ese idioma; todo lo demás, en inglés."
    ) <> "\n\n" <> base
  end

  defp dm_language_nudge(_es, base), do: dm_spanish_nudge(base)

  defp dm_spanish_nudge(base) do
    dgettext(
      "prompts",
      "⚠️ IDIOMA ⚠️ Tu última narración contenía frases en INGLÉS. " <>
        "DEBES narrar, describir y dialogar EXCLUSIVAMENTE en CASTELLANO. " <>
        "Reescribe cualquier término, descripción o línea de diálogo en español. " <>
        "El inglés SOLO está permitido para nombres propios de lugares o personas que la biblia " <>
        "defina explícitamente en ese idioma; todo lo demás, en castellano."
    ) <> "\n\n" <> base
  end

  # True when a text carries enough clearly-English function words to read as
  # English (threshold 5 — a Spanish paragraph almost never hits even 2).
  defp looks_english?(text) do
    words =
      text
      |> String.downcase()
      |> String.replace(~r/[^\p{L}\s]/u, " ")
      |> String.split(~r/\s+/, trim: true)

    Enum.count(words, &MapSet.member?(@english_markers, &1)) >= 5
  end

  # Same threshold for Spanish prose inside an English game.
  defp looks_spanish?(text) do
    words =
      text
      |> String.downcase()
      |> String.replace(~r/[^\p{L}\s]/u, " ")
      |> String.split(~r/\s+/, trim: true)

    Enum.count(words, &MapSet.member?(@spanish_markers, &1)) >= 5
  end

  # Exploration stall: a run of table talk with NO change to the game state —
  # no roll (:dice), no scene change, spawn, combat or inventory movement
  # (:system progress notes). Human declarations do not count as progress by
  # themselves: r6 had 13 declarations of questions to the same NPC, and the
  # old rule (any :action resets) never fired while a human played. Turn
  # markers and "the turn passes to…" notes are filler, so the window holds the
  # newest 10 meaningful events (r6 audit: it used to read the oldest 8).
  # Only fires in exploration (combat has its own end-combat path) and only
  # once 7+ such events piled up, so scene-setting right after setup is safe.
  @spec exploration_limbo?(term(), World.t()) :: boolean()
  def exploration_limbo?(events, %World{phase: :exploration}) when is_list(events) do
    recent =
      events
      |> Enum.reject(&filler?/1)
      |> Enum.take(-10)

    length(recent) >= 7 and not Enum.any?(recent, &progress?/1)
  end

  def exploration_limbo?(game_id, %World{phase: :exploration} = world) do
    exploration_limbo?(Games.recent_events(game_id, 40), world)
  end

  def exploration_limbo?(_, _), do: false

  defp filler?(%{type: :turn}), do: true
  defp filler?(%{type: :system, actor: "turnmaster"}), do: true
  defp filler?(_), do: false

  defp progress?(%{type: :dice}), do: true

  defp progress?(%{type: :system, payload: %{"note" => note}}) when is_binary(note),
    do: note =~ progress_note_pattern(locale())

  defp progress?(_), do: false

  defp progress_note_pattern(:en),
    do: ~r/scene changed|set_scene|spawn|initiative|combat|inventory ·|rest/i

  defp progress_note_pattern(_es),
    do: ~r/escena cambiada|set_scene|spawn|toma la iniciativa|combate|inventario ·|descanso/i

  # ---------------------------------------------------------------------------
  # PC anti-loop: detect when an AI PC re-declares the same non-action turn
  # after turn ("¿subimos al círculo?" x N, "voy a calentar el brazo" x N) and
  # nudge a free turn toward a different local proposal. An answer instead keeps
  # confirmed facts and does not need a new action. The system prompt forbids loops,
  # but prompts alone weren't enough — so we compare the bot's last two
  # narrations and, on a near-duplicate, stitch a hard nudge onto the instruction.
  # Jaccard similarity over word sets (>0.75) catches verbatim repeats and light
  # reformulations without firing on legitimately related turns.
  @pc_repeat_threshold 0.75

  @spec with_pc_anti_loop(term(), String.t(), String.t(), keyword()) :: String.t()
  def with_pc_anti_loop(game_id, current, base_instruction, opts \\ []) do
    case pc_repetition(game_id, current) do
      {:repeating, last_text} ->
        Logger.info(
          "dragonex game #{game_id} PC #{current} stuck in a loop — injecting anti-loop nudge"
        )

        pc_anti_loop_nudge(last_text, base_instruction, Keyword.get(opts, :context, :scene))

      :ok ->
        base_instruction
    end
  end

  # Pull the last two :narration events by this actor and flag a repeat if the
  # texts are highly similar. Ignores tool-only turns (no narration) and the
  # very first turn (nothing to compare against).
  defp pc_repetition(game_id, current) do
    texts =
      game_id
      |> Games.recent_events(40)
      |> Enum.filter(fn e ->
        e.type == :narration and e.actor == current and e.visible_to == "all"
      end)
      |> Enum.map(fn e -> e.payload["text"] || "" end)
      |> Enum.reject(&(&1 == ""))
      |> Enum.take(-2)

    case texts do
      [a, b] when is_binary(a) and is_binary(b) ->
        if text_similarity(a, b) >= @pc_repeat_threshold, do: {:repeating, b}, else: :ok

      _ ->
        :ok
    end
  end

  defp pc_anti_loop_nudge(_last_text, base, :response) do
    dgettext(
      "prompts",
      "⚠️ ANTIBUCLE DETECTADO ⚠️ Tus respuestas recientes se parecen. " <>
        "Este turno contesta la pregunta pendiente con tus propias palabras y tu personalidad. " <>
        "Puedes repetir un dato confirmado si vuelve a preguntarse. " <>
        "No necesitas añadir un gesto ni proponer una acción. No inventes hechos ni un desacuerdo para variar. " <>
        "No copies la puesta en escena de otro compañero ni hagas tiradas. Responde en castellano."
    ) <> "\n\n" <> base
  end

  defp pc_anti_loop_nudge(last_text, base, _context) do
    snippet = String.slice(String.trim(last_text), 0, 140)

    dgettext(
      "prompts",
      "⚠️ ANTIBUCLE DETECTADO ⚠️ En tu último turno dijiste prácticamente lo mismo: «%{snippet}». " <>
        "ESTÁ PROHIBIDO repetir o reformular esa misma intención. " <>
        "ESTE TURNO haz algo DISTINTO y LOCAL, en ESTA escena: un detalle que no hayas mencionado, " <>
        "una frase nueva a un compañero o PNJ, inspeccionar lo que ya está delante, o " <>
        "ability_check(\"<tu nombre>\", \"<skill (stealth, persuasion…) o str|dex|int|wis|cha>\", <DC>) si hay riesgo real. " <>
        "PROHIBIDO: marcharte, viajar, cruzar umbrales, abrir lo que el humano pidió no abrir, " <>
        "ejecutar un plan de varios pasos, o narrar que otro PC te sigue. Responde en castellano.",
      snippet: snippet
    ) <> "\n\n" <> base
  end

  # ===========================================================================
  # Shared text-analysis helpers
  # ===========================================================================

  # Jaccard similarity over normalized word sets. Robust to punctuation,
  # accents, and casing; stopwords are dropped so short function words don't
  # inflate the score. Returns 0.0 for empty inputs.
  defp text_similarity(a, b) do
    set_a = tokenize(a)
    set_b = tokenize(b)

    if MapSet.size(set_a) == 0 or MapSet.size(set_b) == 0 do
      0.0
    else
      inter = MapSet.intersection(set_a, set_b) |> MapSet.size()
      union = MapSet.union(set_a, set_b) |> MapSet.size()
      inter / union
    end
  end

  defp tokenize(text) do
    stopwords = if locale() == :en, do: @pc_stopwords_en, else: @pc_stopwords

    text
    |> normalize_words()
    |> Enum.reject(&MapSet.member?(stopwords, &1))
    |> MapSet.new()
  end

  defp normalize_words(text) do
    text
    |> String.downcase()
    |> String.normalize(:nfd)
    |> String.replace(~r/[\x{0300}-\x{036F}]/u, "")
    |> String.replace(~r/[^\p{L}\p{N}\s]/u, " ")
    |> String.split(~r/\s+/, trim: true)
  end
end
