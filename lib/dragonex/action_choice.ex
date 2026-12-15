defmodule Dragonex.ActionChoice do
  @moduledoc """
  Deterministic pre-declaration disambiguator for human players.

  When a player types a generic action such as «Ataco con todo», «Lanzo un
  hechizo», «Bebo una poción» or an untargeted attack with multiple living
  enemies present, this module inspects the live character sheet and scene
  without calling any LLM (zero tokens, synchronous). If the declaration is
  genuinely ambiguous, it returns `{:choose, %ActionChoice{}}` so the player's
  LiveView can present a compact selector built exclusively from their real
  sheet options and present targets.

  If the player already named a unique weapon/spell/potion and target, only has
  one usable option, is downed/incapacitated, or is speaking/ordering another
  character, `analyze/3` returns `:direct` so the turn proceeds uninterrupted.
  """

  use Gettext, backend: Dragonex.Gettext

  alias Dragonex.{Character, Events, I18n, Monsters, Spell, Terms, Weapon, World}

  alias Dragonex.Heroes.{
    Catalog,
    CatalogAliases,
    Equipment,
    Spells,
    SRDSpells,
    Translations
  }

  alias Dragonex.Rules.{Cantrips, Combat, Consumables, Effects, HealingPotion}

  @type kind :: :weapon | :spell | :potion | :target
  @type target_scope :: :hostile | :ally | :none

  defstruct [
    :text,
    :kind,
    :fixed_item_label,
    :fixed_scope,
    :selected_item,
    :selected_slot,
    :selected_target,
    item_options: [],
    targets_by_scope: %{hostile: [], ally: [], none: []},
    named_by_scope: %{hostile: false, ally: false, none: true},
    needs_item?: false
  ]

  @type t :: %__MODULE__{}

  @incapacitating ~w(unconscious paralyzed stunned petrified)

  @unarmed_or_maneuver ~r/\b(?:punetazo|punetazos|puno|punos|patada|patadas|sin\s+armas|desarmad[oa]|agarro|agarrar|empujo|empujar|derribo|derribar|esquivo|esquivar|estabiliz\w*|primeros\s+auxilios|descanso|descansar|unarmed|punch(?:es|ing)?|kick(?:s|ing)?|grappl(?:e|ing)|shov(?:e|ing)|dodg(?:e|ing)|stabiliz(?:e|ing)|first\s+aid|short\s+rest|long\s+rest|disengage|dash|hide)\b/iu

  @potion_noun ~r/\b(?:pocion|pociones|potion|potions|elixir|elixires|bebedizo|frasco\s+curativo)\b/iu
  @potion_verb ~r/\b(?:bebo|beber|tomo|tomar|uso|usar|aplico|aplicar|doy|dar|administro|administrar|beberme|tomarme|drink|drinking|use|using|quaff|give|giving|feed|feeding|pour|pouring)\b/iu
  @potion_give ~r/\b(?:doy|dar|le\s+doy|darle|administro|administrar|aplico\s+a|give|giving|feed|feeding|pour\b[^.!?]{0,20}\b(?:into|for|to))\b/iu

  @spell_noun ~r/\b(?:hechizo|hechizos|conjuro|conjuros|sortilegio|sortilegios|magia|truco|trucos|cantrip|cantrips|spell|spells|magic|encantamiento)\b/iu
  @cast_verb ~r/\b(?:lanzo|lanzar|tiro|tirar|uso|usar|conjuro|conjurar|echo|echar|tejo|tejer|invoco|invocar|canalizo|canalizar|cast|casting|use|using|channel|channeling)\b/iu
  @spell_verb ~r/\b(?:lanzo|lanzar|lanza|tiro|tirar|uso|usar|conjuro|conjurar|echo|echar|ataco|atacar|tejo|tejer|invoco|invocar|canalizo|canalizar|cast|casting|use|using|throw|channel|channeling)\b/iu
  @cantrip_only ~r/\b(?:truco|trucos|cantrip|cantrips)\b/iu
  @heal_verb ~r/\b(?:curo|curar|curarme|sano|sanar|sanarme|curacion|sanacion|heal|healing|restore|restoring)\b/iu
  @non_spell_heal ~r/\b(?:pocion|pociones|potion|potions|descanso|rest|estabiliz\w*|stabiliz\w*|lay\s+on\s+hands|imposicion\s+de\s+manos|second\s+wind|segundo\s+aliento)\b/iu

  @attack_verb ~r/\b(?:ataco|atacar|golpeo|golpear|(?<!\bme\s)pego|pegarle|le\s+pego|disparo|disparar|dispara|disparale|dispararle|apunto|apuntar|apunalo|apunalar|clavo|clavar|clavale|clavarle|hundo|hundir|hundirle|acuchillo|acuchillar|asesto|asestar|descargo|descargar|ensarto|ensartar|embisto|embestir|arremeto|arremeter|cargo\s+contra|cargar\s+contra|tajo|rajo|arrojo|arrojar|attack|attacking|strike|striking|hit|hitting|shoot|shooting|stab|stabbing|slash|slashing|hack|hacking|cleave|cleaving|smash|smashing|lunge|lunging|thrust|thrusting|charge\s+at|swing\s+at|fire\s+at|loose\s+(?:an?\s+|my\s+)?(?:arrow|bolt|shot))\b/iu
  @ranged_verb ~r/\b(?:disparo|disparar|dispara|disparale|dispararle|shoot|shooting|fire\s+at|loose\s+(?:an?\s+|my\s+)?(?:arrow|bolt|shot))\b/iu
  @thrown_verb ~r/\b(?:arrojo|arrojar|throw|throwing|hurl|hurling)\b/iu

  @self_target ~r/\b(?:me\s+(?:curo|sano|bendigo|protejo|bebo|tomo|aplico|lanzo|echo)|curarme|sanarme|protegerme|beberme|tomarme|a\s+mi\s+mism[oa]|sobre\s+mi|a\s+mi\b|conmigo|myself|on\s+myself|to\s+myself|heal\s+me|cure\s+me|self)\b/iu

  # Distinctive single-word weapon roots (ES & EN) used only when no full name matched.
  @weapon_roots %{
    "espada" => ~w(longsword shortsword greatsword),
    "espadas" => ~w(longsword shortsword greatsword),
    "sword" => ~w(longsword shortsword greatsword),
    "swords" => ~w(longsword shortsword greatsword),
    "arco" => ~w(shortbow longbow),
    "arcos" => ~w(shortbow longbow),
    "bow" => ~w(shortbow longbow),
    "bows" => ~w(shortbow longbow),
    "ballesta" => ~w(light\ crossbow hand\ crossbow heavy\ crossbow),
    "ballestas" => ~w(light\ crossbow hand\ crossbow heavy\ crossbow),
    "crossbow" => ~w(light\ crossbow hand\ crossbow heavy\ crossbow),
    "hacha" => ~w(battleaxe greataxe handaxe),
    "hachas" => ~w(battleaxe greataxe handaxe),
    "axe" => ~w(battleaxe greataxe handaxe),
    "axes" => ~w(battleaxe greataxe handaxe),
    "daga" => ~w(dagger),
    "dagas" => ~w(dagger),
    "dagger" => ~w(dagger),
    "daggers" => ~w(dagger),
    "martillo" => ~w(warhammer light\ hammer maul),
    "hammer" => ~w(warhammer light\ hammer maul),
    "maza" => ~w(mace morningstar flail),
    "mace" => ~w(mace),
    "spear" => ~w(spear),
    "jabalina" => ~w(javelin),
    "jabalinas" => ~w(javelin),
    "javelin" => ~w(javelin),
    "javelins" => ~w(javelin),
    "baston" => ~w(quarterstaff),
    "staff" => ~w(quarterstaff),
    "garrote" => ~w(club greatclub),
    "club" => ~w(club greatclub),
    "estoque" => ~w(rapier),
    "rapier" => ~w(rapier),
    "cimitarra" => ~w(scimitar),
    "scimitar" => ~w(scimitar),
    "honda" => ~w(sling),
    "sling" => ~w(sling),
    "alabarda" => ~w(halberd),
    "halberd" => ~w(halberd),
    "guja" => ~w(glaive),
    "glaive" => ~w(glaive),
    "tridente" => ~w(trident),
    "trident" => ~w(trident),
    "latigo" => ~w(whip),
    "whip" => ~w(whip),
    "dardo" => ~w(dart),
    "dardos" => ~w(dart),
    "dart" => ~w(dart),
    "darts" => ~w(dart),
    "hoz" => ~w(sickle),
    "sickle" => ~w(sickle),
    "mordisco" => ~w(bite),
    "bite" => ~w(bite),
    "garra" => ~w(claw claws talons),
    "garras" => ~w(claw claws talons),
    "claw" => ~w(claw claws),
    "claws" => ~w(claw claws),
    "flecha" => ~w(shortbow longbow),
    "flechas" => ~w(shortbow longbow),
    "arrow" => ~w(shortbow longbow),
    "arrows" => ~w(shortbow longbow),
    "virote" => ~w(light\ crossbow hand\ crossbow heavy\ crossbow),
    "virotes" => ~w(light\ crossbow hand\ crossbow heavy\ crossbow),
    "bolt" => ~w(light\ crossbow hand\ crossbow heavy\ crossbow),
    "bolts" => ~w(light\ crossbow hand\ crossbow heavy\ crossbow)
  }

  @healing_spells MapSet.new([
                    "cure wounds",
                    "healing word",
                    "prayer of healing",
                    "mass cure wounds",
                    "mass healing word",
                    "heal",
                    "mass heal",
                    "regenerate",
                    "spare the dying",
                    "lesser restoration",
                    "greater restoration",
                    "revivify",
                    "raise dead",
                    "resurrection"
                  ])

  @ally_target_spells MapSet.new([
                        "cure wounds",
                        "healing word",
                        "heal",
                        "regenerate",
                        "spare the dying",
                        "lesser restoration",
                        "greater restoration",
                        "revivify",
                        "raise dead",
                        "resurrection",
                        "shield of faith",
                        "sanctuary",
                        "guidance",
                        "resistance",
                        "heroism",
                        "barkskin",
                        "stoneskin",
                        "haste",
                        "death ward",
                        "protection from evil and good",
                        "protection from energy",
                        "warding bond",
                        "invisibility",
                        "enhance ability",
                        "freedom of movement",
                        "fly",
                        "feather fall"
                      ])

  @untargeted_or_aoe_spells MapSet.new([
                              "mage hand",
                              "prestidigitation",
                              "druidcraft",
                              "thaumaturgy",
                              "minor illusion",
                              "dancing lights",
                              "light",
                              "detect magic",
                              "identify",
                              "shield",
                              "mage armor",
                              "false life",
                              "mirror image",
                              "misty step",
                              "expeditious retreat",
                              "find familiar",
                              "pass without trace",
                              "water breathing",
                              "see invisibility",
                              "fire shield",
                              "blur",
                              "blink",
                              "prayer of healing",
                              "mass cure wounds",
                              "mass healing word",
                              "mass heal",
                              "bless",
                              "bane",
                              "aid",
                              "sleep",
                              "burning hands",
                              "thunderwave",
                              "color spray",
                              "shatter",
                              "fireball",
                              "lightning bolt",
                              "cone of cold",
                              "fog cloud",
                              "darkness",
                              "web",
                              "entangle",
                              "faerie fire",
                              "spirit guardians",
                              "spike growth",
                              "moonbeam",
                              "flaming sphere",
                              "call lightning",
                              "hypnotic pattern",
                              "fear",
                              "slow",
                              "stinking cloud",
                              "sleet storm",
                              "ice storm",
                              "wall of fire",
                              "cloudkill",
                              "grease",
                              "silence",
                              "spiritual weapon"
                            ])

  @hostile_target_spells MapSet.new([
                           "magic missile",
                           "hex",
                           "hunter's mark",
                           "ash tithe",
                           "storm stitch",
                           "shard chorus",
                           "fire bolt",
                           "ray of frost",
                           "eldritch blast",
                           "chill touch",
                           "produce flame",
                           "shocking grasp",
                           "sacred flame",
                           "vicious mockery",
                           "poison spray",
                           "acid splash",
                           "toll the dead",
                           "guiding bolt",
                           "inflict wounds",
                           "chromatic orb",
                           "witch bolt",
                           "scorching ray",
                           "ray of sickness",
                           "ray of enfeeblement",
                           "melf's acid arrow",
                           "acid arrow",
                           "command",
                           "charm person",
                           "dissonant whispers",
                           "hideous laughter",
                           "tasha's hideous laughter",
                           "hold person",
                           "hold monster",
                           "blindness/deafness",
                           "heat metal",
                           "suggestion",
                           "bestow curse",
                           "blight",
                           "banishment",
                           "polymorph",
                           "dominate person",
                           "disintegrate",
                           "finger of death",
                           "power word kill",
                           "power word stun",
                           "feeblemind",
                           "flesh to stone",
                           "harm",
                           "phantasmal killer",
                           "vampiric touch"
                         ])

  # ---------------------------------------------------------------- public API

  @doc """
  Analyze a human declaration against the live world and actor sheet.

  Returns `:direct` when no clarification is needed, or `{:choose, %ActionChoice{}}`.
  """
  @spec analyze(String.t(), World.t() | nil, String.t() | nil) :: :direct | {:choose, t()}
  def analyze(text, %World{} = world, actor_name)
      when is_binary(text) and is_binary(actor_name) do
    trimmed = String.trim(text)

    with true <- trimmed != "",
         false <- question?(trimmed),
         %Character{} = actor <- World.present_character(world, actor_name),
         true <- can_choose?(actor),
         own when own != "" <- trimmed |> Events.own_action_text() |> String.trim() do
      norm = normalize(own)

      cond do
        potion_intent?(norm) ->
          analyze_potion(trimmed, norm, actor, world)

        true ->
          case analyze_spell(trimmed, norm, actor, world) do
            {:choose, _} = chosen -> chosen
            :matched_direct -> :direct
            :none -> analyze_weapon(trimmed, norm, actor, world)
          end
      end
    else
      _ -> :direct
    end
  end

  def analyze(_text, _world, _actor_name), do: :direct

  @doc "Re-evaluate an open selector against a fresh World snapshot."
  @spec refresh(t(), World.t() | nil, String.t() | nil) :: {:ok, t()} | :close
  def refresh(%__MODULE__{} = prev, %World{} = world, actor_name) when is_binary(actor_name) do
    with %Character{} = actor <- World.present_character(world, actor_name),
         true <- can_choose?(actor) do
      case analyze(prev.text, world, actor_name) do
        {:choose, fresh} ->
          {:ok, preserve_selections(fresh, prev)}

        :direct ->
          # Keep the modal open if only 1 option/target remains unless all
          # options vanished (e.g. actor lost spells/weapons).
          refresh_narrowed(prev, actor, world)
      end
    else
      _ -> :close
    end
  end

  def refresh(_prev, _world, _actor_name), do: :close

  @doc "Select an item option by its id (validated against enabled options)."
  @spec select_item(t(), String.t()) :: t()
  def select_item(%__MODULE__{} = choice, item_id) when is_binary(item_id) do
    case Enum.find(choice.item_options, &(&1.id == item_id and not &1.disabled?)) do
      nil ->
        choice

      opt ->
        slot =
          cond do
            opt.available_slots == [] -> nil
            choice.selected_slot in opt.available_slots -> choice.selected_slot
            true -> hd(opt.available_slots)
          end

        updated = %{choice | selected_item: opt.id, selected_slot: slot}
        valid_targets = Enum.map(current_targets(updated), & &1.name)

        target =
          if updated.selected_target in valid_targets, do: updated.selected_target, else: nil

        %{updated | selected_target: target}
    end
  end

  def select_item(choice, _), do: choice

  @doc "Select a spell slot level for upcasting (validated against the chosen spell)."
  @spec select_slot(t(), integer() | String.t()) :: t()
  def select_slot(%__MODULE__{} = choice, level) when is_binary(level) do
    case Integer.parse(level) do
      {n, ""} -> select_slot(choice, n)
      _ -> choice
    end
  end

  def select_slot(%__MODULE__{} = choice, level) when is_integer(level) do
    case selected_option(choice) do
      %{available_slots: slots} when is_list(slots) ->
        if level in slots, do: %{choice | selected_slot: level}, else: choice

      _ ->
        choice
    end
  end

  def select_slot(choice, _), do: choice

  @doc "Select a target by name (validated against the current target list)."
  @spec select_target(t(), String.t()) :: t()
  def select_target(%__MODULE__{} = choice, target_name) when is_binary(target_name) do
    if Enum.any?(current_targets(choice), &(&1.name == target_name)) do
      %{choice | selected_target: target_name}
    else
      choice
    end
  end

  def select_target(choice, _), do: choice

  @doc "The currently selected item option map, or nil."
  @spec selected_option(t()) :: map() | nil
  def selected_option(%__MODULE__{selected_item: nil}), do: nil

  def selected_option(%__MODULE__{selected_item: id, item_options: opts}),
    do: Enum.find(opts, &(&1.id == id))

  @doc "The effective target scope (:hostile | :ally | :none) for the current selection."
  @spec current_scope(t()) :: target_scope()
  def current_scope(%__MODULE__{kind: :target, fixed_scope: scope} = choice) do
    scope = scope || :none
    if Map.get(choice.named_by_scope, scope, false), do: :none, else: scope
  end

  def current_scope(%__MODULE__{} = choice) do
    scope =
      case selected_option(choice) do
        %{target_scope: s} ->
          s

        nil ->
          # Before an item is selected, show targets immediately if every enabled
          # option shares the same non-empty scope (e.g. all weapons -> :hostile).
          scopes =
            choice.item_options
            |> Enum.reject(& &1.disabled?)
            |> Enum.map(& &1.target_scope)
            |> Enum.uniq()

          case scopes do
            [single] -> single
            _ -> :none
          end
      end

    if Map.get(choice.named_by_scope, scope, false), do: :none, else: scope
  end

  @doc "Candidate targets for the current selection (empty when none are needed)."
  @spec current_targets(t()) :: [map()]
  def current_targets(%__MODULE__{} = choice) do
    case current_scope(choice) do
      :none ->
        []

      scope ->
        candidates = Map.get(choice.targets_by_scope, scope, [])

        cond do
          length(candidates) >= 2 -> candidates
          choice.kind == :target and candidates != [] -> candidates
          true -> []
        end
    end
  end

  @doc "Whether the player must pick a target before confirming."
  @spec current_needs_target?(t()) :: boolean()
  def current_needs_target?(%__MODULE__{} = choice), do: current_targets(choice) != []

  @doc "Whether all required selections have been made."
  @spec ready?(t()) :: boolean()
  def ready?(%__MODULE__{} = choice) do
    item_ok? =
      if choice.needs_item? do
        case selected_option(choice) do
          %{disabled?: false, available_slots: []} -> true
          %{disabled?: false, available_slots: slots} -> choice.selected_slot in slots
          _ -> false
        end
      else
        true
      end

    target_ok? = not current_needs_target?(choice) or is_binary(choice.selected_target)
    item_ok? and target_ok?
  end

  @doc """
  Combine the original player text with the chosen item/slot/target in the
  active `Dragonex.I18n` locale, preserving the player's own roleplay wording.
  """
  @spec compose(t()) :: String.t()
  def compose(%__MODULE__{} = choice) do
    base = choice.text |> String.trim() |> String.trim_trailing(".")
    detail = detail_phrase(choice, I18n.locale())

    composed =
      if detail == "" do
        String.trim(choice.text)
      else
        "#{base} (#{detail})"
      end

    if byte_size(composed) <= 4096, do: composed, else: String.trim(choice.text)
  end

  # -------------------------------------------------------- potion analysis

  defp potion_intent?(norm) do
    Regex.match?(@potion_noun, norm) and Regex.match?(@potion_verb, norm)
  end

  defp analyze_potion(text, norm, actor, world) do
    options = potion_options(actor)

    if options == [] do
      :direct
    else
      matched = match_potions(norm, options)
      give_other? = Regex.match?(@potion_give, norm) and not Regex.match?(@self_target, norm)
      scope = if give_other?, do: :ally, else: :none
      {targets_map, named_map} = resolve_targets(norm, actor, world, [scope], exclude_self: false)

      case matched do
        [single] ->
          maybe_target_only(text, :potion, single.label, scope, targets_map, named_map)

        _ ->
          usable = Enum.reject(options, & &1.disabled?)

          if length(usable) >= 2 do
            options = Enum.map(options, &Map.put(&1, :target_scope, scope))

            {:choose,
             %__MODULE__{
               text: text,
               kind: :potion,
               item_options: options,
               targets_by_scope: targets_map,
               named_by_scope: named_map,
               needs_item?: true
             }}
          else
            single = List.first(usable)
            label = if single, do: single.label, else: nil
            maybe_target_only(text, :potion, label, scope, targets_map, named_map)
          end
      end
    end
  end

  defp potion_options(%Character{inventory: items}) when is_list(items) do
    order = %{
      "potion of healing" => 1,
      "potion of greater healing" => 2,
      "potion of superior healing" => 3,
      "potion of supreme healing" => 4
    }

    items
    |> Enum.reduce(%{}, fn item, acc ->
      case HealingPotion.stack_key(item) do
        nil -> acc
        key -> Map.update(acc, key, item.qty, &(&1 + item.qty))
      end
    end)
    |> Enum.filter(fn {_key, qty} -> qty > 0 end)
    |> Enum.sort_by(fn {key, _qty} -> Map.get(order, key, 99) end)
    |> Enum.map(fn {key, qty} ->
      label = Catalog.item_label(key)
      dice = HealingPotion.dice(key)

      %{
        id: "potion:" <> key,
        key: key,
        label: label,
        icon: "potion",
        badge: "×#{qty}",
        meta: join([dgettext("ui", "%{dice} PG", dice: dice)]),
        effect: dgettext("ui", "1 acción en combate · cura o reanima a 0 PG"),
        concentration: false,
        concentration_warning: nil,
        level: nil,
        available_slots: [],
        reason: nil,
        disabled?: false,
        target_scope: :none
      }
    end)
  end

  defp potion_options(_), do: []

  defp match_potions(norm, options) do
    tier_checks = [
      {"potion of supreme healing", ~r/\b(?:suprema|supreme)\b/u},
      {"potion of superior healing", ~r/\b(?:superior)\b/u},
      {"potion of greater healing", ~r/\b(?:mayor|greater)\b/u},
      {"potion of healing", ~r/\b(?:normal|estandar|standard|basica|menor)\b/u}
    ]

    matched_keys =
      for {key, regex} <- tier_checks, Regex.match?(regex, norm), do: key

    case matched_keys do
      [] -> []
      keys -> Enum.filter(options, &(&1.key in keys))
    end
  end

  # --------------------------------------------------------- spell analysis

  defp analyze_spell(text, norm, actor, world) do
    all_options = spell_options(actor, world)

    if all_options == [] do
      maybe_heal_with_potions(text, norm, actor, world)
    else
      named_spells =
        if spell_invocation_context?(norm) do
          match_spells(norm, all_options)
        else
          []
        end

      cond do
        length(named_spells) == 1 ->
          spell = hd(named_spells)

          if spell.disabled? do
            :matched_direct
          else
            {targets_map, named_map} =
              resolve_targets(norm, actor, world, [spell.target_scope], exclude_self: false)

            case maybe_target_only(
                   text,
                   :spell,
                   spell.label,
                   spell.target_scope,
                   targets_map,
                   named_map
                 ) do
              {:choose, _} = chosen -> chosen
              :direct -> :matched_direct
            end
          end

        length(named_spells) >= 2 ->
          build_spell_choice(text, norm, actor, world, named_spells)

        explicit_spell_intent?(norm) ->
          filtered =
            cond do
              Regex.match?(@cantrip_only, norm) ->
                Enum.filter(all_options, &(&1.level == 0))

              healing_spell_intent?(norm) ->
                healers = Enum.filter(all_options, &MapSet.member?(@healing_spells, &1.key))
                if healers != [], do: healers, else: all_options

              true ->
                all_options
            end

          build_spell_choice(text, norm, actor, world, filtered)

        healing_spell_intent?(norm) ->
          healers = Enum.filter(all_options, &MapSet.member?(@healing_spells, &1.key))

          cond do
            healers != [] ->
              build_spell_choice(text, norm, actor, world, healers)

            true ->
              maybe_heal_with_potions(text, norm, actor, world)
          end

        true ->
          :none
      end
    end
  end

  defp maybe_heal_with_potions(text, norm, actor, world) do
    if healing_spell_intent?(norm) do
      case analyze_potion(text, norm, actor, world) do
        {:choose, _} = chosen -> chosen
        :direct -> :none
      end
    else
      :none
    end
  end

  defp explicit_spell_intent?(norm) do
    Regex.match?(@spell_noun, norm) and Regex.match?(@spell_verb, norm)
  end

  # Guard named spells against accidental nouns like «Levanto mi escudo y ataco»
  # or «Ataco bajo la luz»: require a casting/healing verb or a short standalone
  # spell declaration (no weapon attack verb without a spell noun).
  defp spell_invocation_context?(norm) do
    Regex.match?(@cast_verb, norm) or
      healing_spell_intent?(norm) or
      Regex.match?(@spell_noun, norm) or
      (not Regex.match?(@attack_verb, norm) and length(String.split(norm, " ", trim: true)) <= 3)
  end

  defp healing_spell_intent?(norm) do
    Regex.match?(@heal_verb, norm) and not Regex.match?(@non_spell_heal, norm)
  end

  defp build_spell_choice(text, norm, actor, world, options) do
    usable = Enum.reject(options, & &1.disabled?)

    cond do
      length(usable) >= 2 ->
        scopes = usable |> Enum.map(& &1.target_scope) |> Enum.uniq()

        {targets_map, named_map} =
          resolve_targets(norm, actor, world, scopes, exclude_self: false)

        {:choose,
         %__MODULE__{
           text: text,
           kind: :spell,
           item_options: options,
           targets_by_scope: targets_map,
           named_by_scope: named_map,
           needs_item?: true
         }}

      length(usable) == 1 ->
        single = hd(usable)

        {targets_map, named_map} =
          resolve_targets(norm, actor, world, [single.target_scope], exclude_self: false)

        case maybe_target_only(
               text,
               :spell,
               single.label,
               single.target_scope,
               targets_map,
               named_map
             ) do
          {:choose, _} = chosen -> chosen
          :direct -> :matched_direct
        end

      true ->
        :matched_direct
    end
  end

  defp spell_options(%Character{spells: spells} = actor, %World{} = world)
       when is_list(spells) do
    slots = world.spell_slots[actor.name]

    spells
    |> Enum.uniq_by(&canonical_spell_key/1)
    |> Enum.map(&build_spell_option(&1, actor, world, slots))
    |> Enum.sort_by(&{&1.disabled?, &1.level || 0, &1.label})
  end

  defp spell_options(_, _), do: []

  defp build_spell_option(%Spell{} = raw_spell, actor, world, slots) do
    spell = Cantrips.scaled_spell(raw_spell, actor.level)
    key = canonical_spell_key(spell)
    data = lookup_spell_data(key, spell)
    label = Terms.spell(data.name)
    level = spell.level || 0
    kind = spell.kind || Map.get(data, :kind)
    concentration = Map.get(data, :concentration) == true

    available_slots =
      if level > 0 and is_map(slots) do
        slots
        |> Enum.filter(fn {tier, rem} -> is_integer(tier) and tier >= level and rem > 0 end)
        |> Enum.map(&elem(&1, 0))
        |> Enum.sort()
      else
        []
      end

    reason = spell_unavailable_reason(actor, world, key, slots, level, available_slots)

    conc_warning =
      if concentration and is_binary(actor.concentrating) and actor.concentrating != "" and
           normalize(actor.concentrating) != normalize(key) do
        dgettext("ui", "Romperá concentración en %{spell}",
          spell: Terms.spell(actor.concentrating)
        )
      end

    slot_meta =
      if level > 0 and is_map(slots) do
        rem_at_base = Map.get(slots, level, 0)

        if rem_at_base > 0 do
          dgettext("ui", "Nv %{level} (%{rem})", level: level, rem: rem_at_base)
        else
          dgettext("ui", "Nv %{level}", level: level)
        end
      else
        dgettext("ui", "Truco")
      end

    bonus_or_dc =
      case kind do
        :attack when not is_nil(spell.casting_ability) ->
          dgettext("ui", "Ataque %{bonus}",
            bonus: signed(Combat.spell_attack_bonus(actor, spell))
          )

        :save when not is_nil(spell.casting_ability) and not is_nil(spell.save_ability) ->
          dgettext("ui", "Salv. %{ability} CD %{dc}",
            ability: Translations.ability_short(spell.save_ability),
            dc: Combat.spell_save_dc(actor, spell)
          )

        _ ->
          nil
      end

    dmg =
      if is_binary(spell.dice) and spell.dice != "" do
        String.trim("#{spell.dice} #{Terms.damage_type(spell.damage_type)}")
      end

    %{
      id: "spell:" <> key,
      key: key,
      raw_name: spell.name,
      label: label,
      icon: spell_icon(key, kind, spell),
      badge: if(level == 0, do: dgettext("ui", "T"), else: dgettext("ui", "N%{n}", n: level)),
      concentration: concentration,
      concentration_warning: conc_warning,
      level: level,
      available_slots: available_slots,
      slot_counts: if(is_map(slots), do: slots, else: %{}),
      meta: join([slot_meta, bonus_or_dc, dmg]),
      effect: short_effect(Catalog.spell_effect(data) || spell.effect),
      reason: reason,
      disabled?: reason != nil,
      target_scope: spell_target_scope(key, kind, data)
    }
  end

  defp spell_unavailable_reason(%{wild_shape: shape}, _, _, _, _, _) when not is_nil(shape),
    do: dgettext("ui", "Vuelve a tu forma original para lanzar conjuros.")

  defp spell_unavailable_reason(%{raging: true}, _, _, _, _, _),
    do: dgettext("ui", "No puedes lanzar conjuros en Furia.")

  defp spell_unavailable_reason(_, %{phase: phase}, "shield", _, _, _) when phase != :combat,
    do: dgettext("ui", "Solo puede lanzarse en combate.")

  defp spell_unavailable_reason(_, _, _, slots, level, []) when level > 0 and is_map(slots),
    do: dgettext("ui", "Sin casillas disponibles")

  defp spell_unavailable_reason(_, _, _, _, _, _), do: nil

  defp spell_target_scope(key, kind, data) do
    cond do
      Map.get(data, :range) == "Self" -> :none
      MapSet.member?(@untargeted_or_aoe_spells, key) -> :none
      MapSet.member?(@ally_target_spells, key) -> :ally
      MapSet.member?(@hostile_target_spells, key) -> :hostile
      kind == :attack -> :hostile
      kind == :save -> :hostile
      true -> :none
    end
  end

  defp spell_icon(key, kind, spell) do
    cond do
      MapSet.member?(@healing_spells, key) ->
        "heart"

      key in ~w(shield mage\ armor false\ life shield\ of\ faith sanctuary bless guidance resistance heroism aid barkskin stoneskin haste death\ ward protection\ from\ evil\ and\ good protection\ from\ energy warding\ bond) ->
        "shield"

      kind == :attack ->
        "fire"

      spell.damage_type not in [nil, ""] ->
        "fire"

      true ->
        "orb"
    end
  end

  defp canonical_spell_key(%Spell{name: name}) do
    key = CatalogAliases.spell(String.downcase(name || ""))
    if key == "firebolt", do: "fire bolt", else: key
  end

  defp lookup_spell_data(key, spell) do
    Enum.find(SRDSpells.all(), &(&1.name == key)) ||
      Enum.find(Spells.builtin(), &(&1.name == key)) ||
      spell
  end

  defp match_spells(norm, options) do
    Enum.filter(options, fn opt ->
      aliases =
        [
          opt.key,
          opt.raw_name,
          Terms.spell(opt.key, :es),
          Terms.spell(opt.key, :en),
          Catalog.spell_label(opt.key, :es),
          Catalog.spell_label(opt.key, :en)
        ]
        |> Enum.map(&normalize/1)
        |> Enum.reject(&(&1 == ""))
        |> Enum.uniq()

      Enum.any?(aliases, &contains_phrase?(norm, &1))
    end)
  end

  # -------------------------------------------------------- weapon analysis

  defp analyze_weapon(text, norm, actor, world) do
    cond do
      Regex.match?(@unarmed_or_maneuver, norm) ->
        :direct

      not weapon_attack_intent?(norm) ->
        :direct

      true ->
        all_weapons = weapon_options(actor)

        if all_weapons == [] do
          :direct
        else
          {targets_map, named_map} =
            resolve_targets(norm, actor, world, [:hostile], exclude_self: true)

          case match_weapons(norm, all_weapons) do
            {:unique, weapon} ->
              if weapon.disabled? do
                :direct
              else
                maybe_target_only(text, :weapon, weapon.label, :hostile, targets_map, named_map)
              end

            {:narrowed, candidates} ->
              build_weapon_choice(text, candidates, targets_map, named_map)

            :none ->
              candidates = filter_weapons_by_verb(norm, all_weapons)
              build_weapon_choice(text, candidates, targets_map, named_map)
          end
        end
    end
  end

  defp weapon_attack_intent?(norm) do
    Regex.match?(@attack_verb, norm)
  end

  defp build_weapon_choice(text, candidates, targets_map, named_map) do
    usable = Enum.reject(candidates, & &1.disabled?)

    cond do
      length(usable) >= 2 ->
        {:choose,
         %__MODULE__{
           text: text,
           kind: :weapon,
           item_options: candidates,
           targets_by_scope: targets_map,
           named_by_scope: named_map,
           needs_item?: true
         }}

      length(usable) == 1 ->
        single = hd(usable)
        maybe_target_only(text, :weapon, single.label, :hostile, targets_map, named_map)

      true ->
        :direct
    end
  end

  defp filter_weapons_by_verb(norm, weapons) do
    cond do
      Regex.match?(@ranged_verb, norm) ->
        ranged = Enum.filter(weapons, & &1.ranged?)
        if ranged != [], do: ranged, else: weapons

      Regex.match?(@thrown_verb, norm) ->
        thrown = Enum.filter(weapons, &(Equipment.thrown_range(&1.key) != nil))
        if thrown != [], do: thrown, else: weapons

      true ->
        weapons
    end
  end

  defp weapon_options(%Character{weapons: weapons} = actor) when is_list(weapons) do
    weapons
    |> Enum.uniq_by(&String.downcase(&1.name || ""))
    |> Enum.map(&build_weapon_option(&1, actor))
    |> Enum.sort_by(& &1.disabled?)
  end

  defp weapon_options(_), do: []

  defp build_weapon_option(%Weapon{} = weapon, actor) do
    key = String.downcase(weapon.name || "")

    label =
      case {Catalog.weapon_label(key), Terms.weapon(key)} do
        {^key, ^key} -> weapon.name
        {^key, natural} -> String.capitalize(natural)
        {translated, _} -> translated
      end

    ammo = Consumables.ammo_for(weapon)
    ammo_left = if ammo, do: Consumables.ammo_count(actor, ammo), else: nil

    reason =
      if ammo && ammo_left == 0 do
        dgettext("ui", "Sin %{ammo}", ammo: String.downcase(Translations.item(ammo)))
      end

    atk = signed(Combat.weapon_attack_bonus(actor, weapon))
    dmg_mod = Combat.weapon_damage_bonus(actor, weapon)
    dmg_expr = format_damage(weapon.dice, dmg_mod, weapon.damage_type)

    ammo_note =
      if ammo && ammo_left > 0 do
        "#{ammo_left} #{String.downcase(Translations.item(ammo))}"
      end

    props =
      join([
        if(weapon.ranged,
          do: dgettext("ui", "A distancia"),
          else: dgettext("ui", "Cuerpo a cuerpo")
        ),
        weapon.finesse && dgettext("ui", "Sutil"),
        ammo_note
      ])

    %{
      id: "weapon:" <> key,
      key: key,
      raw_name: weapon.name,
      label: label,
      icon: if(weapon.ranged, do: "bow", else: "swords"),
      badge: atk,
      meta: dmg_expr,
      effect: props,
      concentration: false,
      concentration_warning: nil,
      level: nil,
      available_slots: [],
      reason: reason,
      disabled?: reason != nil,
      ranged?: weapon.ranged == true,
      target_scope: :hostile
    }
  end

  defp match_weapons(norm, options) do
    exact =
      Enum.filter(options, fn opt ->
        full_aliases =
          [
            opt.key,
            opt.raw_name,
            Catalog.weapon_label(opt.key, :es),
            Catalog.weapon_label(opt.key, :en),
            Terms.weapon(opt.key, :es),
            Terms.weapon(opt.key, :en)
          ]
          |> Enum.map(&normalize/1)
          |> Enum.reject(&(&1 == ""))
          |> Enum.uniq()

        Enum.any?(full_aliases, &contains_weapon_alias?(norm, &1))
      end)

    case exact do
      [one] ->
        {:unique, one}

      [_ | _] = many ->
        {:narrowed, many}

      [] ->
        root_matched =
          root_keys(norm)
          |> then(fn keys -> Enum.filter(options, &(&1.key in keys)) end)

        case root_matched do
          [one] -> {:unique, one}
          [_ | _] = many -> {:narrowed, many}
          [] -> :none
        end
    end
  end

  # -------------------------------------------------------- target analysis

  defp maybe_target_only(_text, _kind, _label, :none, _targets_map, _named_map), do: :direct

  defp maybe_target_only(text, _kind, label, scope, targets_map, named_map) do
    named? = Map.get(named_map, scope, false)
    candidates = Map.get(targets_map, scope, [])

    if not named? and length(candidates) >= 2 do
      {:choose,
       %__MODULE__{
         text: text,
         kind: :target,
         fixed_item_label: label,
         fixed_scope: scope,
         item_options: [],
         targets_by_scope: targets_map,
         named_by_scope: named_map,
         needs_item?: false
       }}
    else
      :direct
    end
  end

  defp resolve_targets(norm, actor, world, scopes, opts) do
    hostiles = hostile_candidates(world, actor)
    allies = ally_candidates(world, actor, Keyword.get(opts, :exclude_self, false))

    {hostile_list, hostile_named?} = match_targets(norm, hostiles, false)

    {ally_list, ally_named?} =
      if :ally in scopes and Regex.match?(@self_target, norm) do
        {[], true}
      else
        match_targets(norm, allies, false)
      end

    {%{hostile: hostile_list, ally: ally_list, none: []},
     %{hostile: hostile_named?, ally: ally_named?, none: true}}
  end

  defp hostile_candidates(%World{} = world, %Character{name: actor_name}) do
    ordered_present_characters(world)
    |> Enum.filter(fn c -> c.side == "enemy" and c.name != actor_name and (c.hp || 0) > 0 end)
    |> Enum.map(&target_entry(&1, :hostile, actor_name))
  end

  defp ally_candidates(%World{} = world, %Character{name: actor_name}, exclude_self?) do
    ordered_present_characters(world)
    |> Enum.filter(fn c ->
      c.side == "pc" and (not exclude_self? or c.name != actor_name) and not dead_pc?(c)
    end)
    |> Enum.sort_by(fn c ->
      downed_rank = if (c.hp || 0) <= 0, do: 0, else: 1
      wounded_rank = if (c.hp || 0) < (c.max_hp || 0), do: 0, else: 1
      self_rank = if c.name == actor_name, do: 1, else: 0
      {downed_rank, wounded_rank, self_rank, c.name}
    end)
    |> Enum.map(&target_entry(&1, if(&1.name == actor_name, do: :self, else: :ally), actor_name))
  end

  defp ordered_present_characters(%World{initiative_order: order} = world) do
    present = World.present_characters(world)

    in_order =
      for name <- order || [], %Character{} = c <- [Map.get(present, name)], do: c

    seen = MapSet.new(Enum.map(in_order, & &1.name))

    rest =
      present
      |> Map.values()
      |> Enum.reject(&MapSet.member?(seen, &1.name))
      |> Enum.sort_by(& &1.name)

    in_order ++ rest
  end

  defp target_entry(%Character{} = c, kind, actor_name) do
    ac = if is_integer(c.ac), do: Effects.effective_ac(c), else: "?"
    downed? = (c.hp || 0) <= 0

    %{
      name: c.name,
      kind: kind,
      self?: c.name == actor_name,
      hp: c.hp || 0,
      max_hp: c.max_hp || 0,
      hp_pct: hp_pct(c),
      hp_line:
        dgettext("ui", "HP %{hp}/%{max_hp} · CA %{ac}", hp: c.hp, max_hp: c.max_hp, ac: ac),
      downed?: downed?,
      icon:
        cond do
          downed? -> "skull"
          kind == :hostile -> "swords"
          true -> "shield"
        end,
      words: target_words(c)
    }
  end

  defp match_targets(_norm, [], _), do: {[], false}

  defp match_targets(norm, candidates, _) do
    exact = Enum.filter(candidates, &contains_phrase?(norm, normalize(&1.name)))

    case exact do
      [_one] ->
        {[], true}

      [_ | _] = many ->
        {many, false}

      [] ->
        by_word =
          Enum.filter(candidates, fn c ->
            Enum.any?(c.words, &contains_phrase?(norm, &1))
          end)

        case by_word do
          [_one] -> {[], true}
          [_ | _] = many -> {many, false}
          [] -> {candidates, false}
        end
    end
  end

  defp target_words(%Character{name: name} = c) do
    [name, Monsters.kind_of(c)]
    |> Enum.reject(&is_nil/1)
    |> Enum.flat_map(fn text ->
      text
      |> normalize()
      |> String.split(~r/[\s_-]+/u, trim: true)
      |> Enum.filter(&(String.length(&1) >= 3))
    end)
    |> Enum.uniq()
  end

  # -------------------------------------------------------- refresh helpers

  defp preserve_selections(fresh, prev) do
    fresh =
      if is_binary(prev.selected_item) do
        select_item(fresh, prev.selected_item)
      else
        fresh
      end

    fresh =
      if is_integer(prev.selected_slot) do
        select_slot(fresh, prev.selected_slot)
      else
        fresh
      end

    if is_binary(prev.selected_target) do
      select_target(fresh, prev.selected_target)
    else
      fresh
    end
  end

  defp refresh_narrowed(%__MODULE__{kind: :target, fixed_scope: scope} = prev, actor, world) do
    candidates =
      case scope do
        :hostile -> hostile_candidates(world, actor)
        :ally -> ally_candidates(world, actor, false)
        _ -> []
      end

    if candidates == [] do
      :close
    else
      targets_by_scope = Map.put(prev.targets_by_scope, scope, candidates)

      selected_target =
        cond do
          prev.selected_target in Enum.map(candidates, & &1.name) -> prev.selected_target
          length(candidates) == 1 -> hd(candidates).name
          true -> nil
        end

      {:ok, %{prev | targets_by_scope: targets_by_scope, selected_target: selected_target}}
    end
  end

  defp refresh_narrowed(%__MODULE__{} = prev, actor, world) do
    options =
      case prev.kind do
        :weapon -> weapon_options(actor)
        :spell -> spell_options(actor, world)
        :potion -> potion_options(actor)
        _ -> []
      end

    usable = Enum.reject(options, & &1.disabled?)

    if usable == [] do
      :close
    else
      scopes = usable |> Enum.map(& &1.target_scope) |> Enum.uniq()
      norm = prev.text |> Events.own_action_text() |> normalize()

      {targets_map, named_map} =
        resolve_targets(norm, actor, world, scopes, exclude_self: prev.kind == :weapon)

      updated = %{
        prev
        | item_options: options,
          targets_by_scope: targets_map,
          named_by_scope: named_map
      }

      {:ok, preserve_selections(updated, prev)}
    end
  end

  # --------------------------------------------------------- text composing

  defp detail_phrase(%__MODULE__{kind: :target, selected_target: target, fixed_scope: scope}, :es)
       when is_binary(target) do
    prep = if scope == :hostile, do: "contra", else: "sobre"
    "#{prep} #{target}"
  end

  defp detail_phrase(%__MODULE__{kind: :target, selected_target: target, fixed_scope: scope}, _en)
       when is_binary(target) do
    prep = if scope == :hostile, do: "against", else: "on"
    "#{prep} #{target}"
  end

  defp detail_phrase(%__MODULE__{kind: :weapon} = choice, locale) do
    item = selected_option(choice)
    target = choice.selected_target

    case {locale, item, target} do
      {:es, %{label: label}, t} when is_binary(t) -> "con #{label} contra #{t}"
      {:es, %{label: label}, nil} -> "con #{label}"
      {_, %{label: label}, t} when is_binary(t) -> "with #{label} against #{t}"
      {_, %{label: label}, nil} -> "with #{label}"
      _ -> ""
    end
  end

  defp detail_phrase(%__MODULE__{kind: :spell} = choice, locale) do
    item = selected_option(choice)
    target = choice.selected_target
    slot = choice.selected_slot

    case item do
      %{label: label, level: base_level, target_scope: scope} ->
        upcast? =
          is_integer(slot) and is_integer(base_level) and base_level > 0 and slot > base_level

        spell_bit =
          case {locale, upcast?} do
            {:es, true} -> "#{label} a nivel #{slot}"
            {_, true} -> "#{label} at level #{slot}"
            _ -> label
          end

        case {locale, target, scope} do
          {:es, t, :hostile} when is_binary(t) -> "#{spell_bit} contra #{t}"
          {:es, t, _} when is_binary(t) -> "#{spell_bit} sobre #{t}"
          {_, t, :hostile} when is_binary(t) -> "#{spell_bit} against #{t}"
          {_, t, _} when is_binary(t) -> "#{spell_bit} on #{t}"
          _ -> spell_bit
        end

      _ ->
        ""
    end
  end

  defp detail_phrase(%__MODULE__{kind: :potion} = choice, locale) do
    item = selected_option(choice)
    target = choice.selected_target

    case {locale, item, target} do
      {:es, %{label: label}, t} when is_binary(t) -> "#{label} para #{t}"
      {:es, %{label: label}, nil} -> label
      {_, %{label: label}, t} when is_binary(t) -> "#{label} for #{t}"
      {_, %{label: label}, nil} -> label
      _ -> ""
    end
  end

  defp detail_phrase(_, _), do: ""

  # ------------------------------------------------------------ utilities

  defp question?(trimmed) do
    clean = String.trim_trailing(trimmed, ~s(»"” ))
    String.ends_with?(clean, "?") or String.starts_with?(trimmed, "¿")
  end

  defp root_keys(norm) do
    base =
      Enum.flat_map(@weapon_roots, fn {root, keys} ->
        if contains_phrase?(norm, root), do: keys, else: []
      end)

    # «lanza» is both a noun (spear) and a 3rd-person verb («se lanza al ataque»).
    spear =
      if Regex.match?(~r/\b(?:la|mi|su|una|con|de)\s+lanza\b/u, norm) do
        ~w(spear pike lance)
      else
        []
      end

    Enum.uniq(base ++ spear)
  end

  defp can_choose?(%Character{hp: hp, conditions: conditions}) do
    (hp || 0) > 0 and not incapacitated?(conditions)
  end

  defp incapacitated?(conditions) when is_list(conditions) do
    Enum.any?(conditions, fn
      %{name: name} -> String.downcase(to_string(name)) in @incapacitating
      %{"name" => name} -> String.downcase(to_string(name)) in @incapacitating
      name when is_binary(name) -> String.downcase(name) in @incapacitating
      _ -> false
    end)
  end

  defp incapacitated?(_), do: false

  defp dead_pc?(%Character{hp: hp, death_saves: %{fails: fails}})
       when is_integer(hp) and hp <= 0 and is_integer(fails) and fails >= 3,
       do: true

  defp dead_pc?(%Character{hp: hp, death_saves: %{"fails" => fails}})
       when is_integer(hp) and hp <= 0 and is_integer(fails) and fails >= 3,
       do: true

  defp dead_pc?(_), do: false

  defp hp_pct(%Character{hp: hp, max_hp: max})
       when is_integer(hp) and is_integer(max) and max > 0,
       do: min(100, max(0, round(hp * 100 / max)))

  defp hp_pct(_), do: 0

  defp format_damage(dice, mod, type) when is_binary(dice) and dice != "" do
    mod_str =
      cond do
        mod > 0 -> "+#{mod}"
        mod < 0 -> "#{mod}"
        true -> ""
      end

    String.trim("#{dice}#{mod_str} #{Terms.damage_type(type)}")
  end

  defp format_damage(_, _, type), do: Terms.damage_type(type)

  defp signed(n) when is_integer(n) and n >= 0, do: "+#{n}"
  defp signed(n) when is_integer(n), do: "#{n}"

  defp short_effect(nil), do: nil

  defp short_effect(text) do
    text = text |> to_string() |> String.replace(~r/\s+/u, " ") |> String.trim()

    case String.split_at(text, 120) do
      {all, ""} -> all
      {start, _} -> String.replace(start, ~r/\s+\S*$/u, "") <> "…"
    end
  end

  defp normalize(nil), do: ""

  defp normalize(text) do
    text
    |> to_string()
    |> String.normalize(:nfd)
    |> String.downcase()
    |> String.replace(~r/\p{Mn}/u, "")
    |> String.replace(~r/[^\p{L}\p{N}\s'-]+/u, " ")
    |> String.replace(~r/\s+/u, " ")
    |> String.trim()
  end

  defp contains_weapon_alias?(norm, "lanza") do
    Regex.match?(~r/\b(?:la|mi|su|una|esa|esta|con|de)\s+lanza\b/u, norm)
  end

  defp contains_weapon_alias?(norm, alias_str), do: contains_phrase?(norm, alias_str)

  defp contains_phrase?(haystack, needle) when is_binary(needle) and needle != "" do
    Regex.match?(~r/(?<![\p{L}\p{N}])#{Regex.escape(needle)}(?![\p{L}\p{N}])/u, haystack)
  end

  defp contains_phrase?(_, _), do: false

  defp join(parts), do: parts |> Enum.reject(&(&1 in [nil, false, ""])) |> Enum.join(" · ")
end
