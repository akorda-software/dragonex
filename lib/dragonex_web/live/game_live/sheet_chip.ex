defmodule DragonexWeb.GameLive.SheetChip do
  @moduledoc """
  Localized sheet entries. The table decides who gets a draft button.
  Entries never send actions to Game and only consult live state and catalogues.
  """
  use Phoenix.Component
  use Gettext, backend: Dragonex.Gettext

  alias Dragonex.Terms

  alias Dragonex.Heroes.{
    Catalog,
    CatalogAliases,
    Equipment,
    Progression,
    Spells,
    SRDSpells,
    Translations
  }

  alias Dragonex.Rules.{Cantrips, Consumables, HealingPotion}

  defstruct [:icon, :label, :meta, :effect, :state, :reason, :phrase, :badge, :concentration]

  attr(:info, :map, required: true)
  attr(:interactive, :boolean, required: true)

  def chip(assigns) do
    assigns = assign(assigns, :enabled, assigns.interactive and is_nil(assigns.info.reason))

    ~H"""
    <.dynamic_tag
      tag_name={if @interactive, do: "button", else: "span"}
      {if @interactive, do: [type: "button"], else: [tabindex: "0", role: "group"]}
      class={["sheet-chip", @info.reason && "is-unavailable"]}
      aria-label={join([@info.label, @info.state, @info.reason])}
      aria-disabled={if @interactive and not @enabled, do: "true"}
      data-meta={@info.meta}
      data-effect={@info.effect}
      data-state={@info.state}
      data-reason={@info.reason}
      data-insert={if @enabled, do: @info.phrase}
      data-hint={if @enabled, do: dgettext("ui", "Añadir al borrador")}
    >
      <i class={"px px-#{@info.icon}"} aria-hidden="true"></i>
      <span class="chip-label">{@info.label}</span>
      <span :if={@info.badge} class="spell-badges" aria-hidden="true">
        <span>{@info.badge}</span><span :if={@info.concentration} class="spell-concentration">C</span>
      </span>
    </.dynamic_tag>
    """
  end

  def weapon(weapon) do
    key = String.downcase(weapon.name)

    # Wild Shape uses the natural attacks of the bestiary. Preserve the
    # player's capitalization when neither catalogue recognizes the name.
    label =
      case {Catalog.weapon_label(key), Terms.weapon(key)} do
        {^key, ^key} -> weapon.name
        {^key, natural} -> String.capitalize(natural)
        {label, _} -> label
      end

    properties = [
      if(weapon.ranged,
        do: dgettext("ui", "A distancia"),
        else: dgettext("ui", "Cuerpo a cuerpo")
      ),
      weapon.finesse && dgettext("ui", "Sutil"),
      Consumables.ammo_for(weapon) && dgettext("ui", "Munición")
    ]

    %__MODULE__{
      label: label,
      icon: if(weapon.ranged, do: "bow", else: "swords"),
      meta: damage(weapon),
      effect: join(properties),
      phrase: dgettext("ui", "Ataco con %{weapon} a", weapon: label) <> " "
    }
  end

  defp damage(%{dice: dice, damage_type: type}) do
    String.trim("#{dice} #{Terms.damage_type(type)}")
  end

  def item(item) do
    key = HealingPotion.stack_key(item)
    label = Catalog.item_label(key || item)
    kind = Translations.item_kind(item.kind) |> String.capitalize()

    case HealingPotion.dice(key) do
      nil ->
        %__MODULE__{
          label: label,
          icon: item_icon(item),
          meta: join([kind, "×#{item.qty}"]),
          phrase: use_phrase(label)
        }

      dice ->
        %__MODULE__{
          label: label,
          icon: "potion",
          meta: join([dgettext("ui", "%{dice} PG", dice: dice), "×#{item.qty}"]),
          effect: dgettext("ui", "1 acción en combate · cura o reanima a 0 PG"),
          phrase: dgettext("ui", "Bebo mi %{potion}", potion: label)
        }
    end
  end

  defp item_icon(%{kind: :weapon}), do: "swords"
  defp item_icon(%{kind: :armor}), do: "shield"
  defp item_icon(%{kind: :ammo}), do: "bow"
  defp item_icon(%{kind: :consumable}), do: "potion"
  defp item_icon(%{kind: :focus}), do: "orb"

  @gear_icons for {equipment, icon} <- [
                    {Equipment.weapons(), "swords"},
                    {Equipment.armors(), "shield"}
                  ],
                  key <- Map.keys(equipment),
                  label <- [key, String.downcase(Catalog.item_label(key, :es))],
                  into: %{},
                  do: {label, icon}

  defp item_icon(%{name: name} = item) do
    # Found objects usually arrive as generic gear, in either table language.
    cond do
      icon = @gear_icons[String.downcase(name)] ->
        icon

      Consumables.weapon_key(item) ->
        "swords"

      name =~ ~r/\b(poci[oó]n|potion|elixir)\b/iu ->
        "potion"

      name =~ ~r/\b(llaves?|keys?)\b/iu ->
        "key"

      name =~ ~r/\b(antorchas?|torch|torches)\b/iu ->
        "torch"

      name =~ ~r/\b(libros?|grimorios?|spellbooks?|books?|tomes?)\b/iu ->
        "book"

      name =~ ~r/\b(pergaminos?|cartas?|mapas?|notas?|scrolls?|letters?|maps?|notes?)\b/iu ->
        "scroll"

      name =~ ~r/\b(armadura|escudo|armou?r|shield)\b/iu ->
        "shield"

      name =~ ~r/\b(flechas?|arrows?|virotes?|bolts?)\b/iu ->
        "bow"

      true ->
        "bag"
    end
  end

  # Read the already loaded descriptions, without rebuilding the merged
  # catalogue for every tap. Dice and other mechanics come from the live PC.
  defp spell_data(spell) do
    key = CatalogAliases.spell(String.downcase(spell.name))
    key = if key == "firebolt", do: "fire bolt", else: key

    Enum.find(SRDSpells.all(), &(&1.name == key)) ||
      Enum.find(Spells.builtin(), &(&1.name == key)) || spell
  end

  @untargeted [
    "mage hand",
    "prestidigitation",
    "druidcraft",
    "thaumaturgy",
    "minor illusion",
    "dancing lights",
    "prayer of healing"
  ]
  @healing [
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
  ]
  @support [
    "shield",
    "mage armor",
    "false life",
    "shield of faith",
    "sanctuary",
    "bless",
    "guidance",
    "resistance",
    "heroism",
    "aid",
    "barkskin",
    "stoneskin",
    "haste",
    "death ward",
    "protection from evil and good",
    "protection from energy",
    "warding bond"
  ]

  def spell(spell, card, world) do
    spell = Cantrips.scaled_spell(spell, card.level)
    data = spell_data(spell)
    label = Terms.spell(data.name)
    level = spell.level || 0
    kind = spell.kind || data.kind
    icon = spell_icon(data.name, kind, spell)
    concentration = Map.get(data, :concentration)
    slots = world && world.spell_slots[card.name]

    %__MODULE__{
      label: label,
      icon: icon,
      badge: if(level == 0, do: dgettext("ui", "T"), else: dgettext("ui", "N%{n}", n: level)),
      concentration: concentration,
      meta:
        join([
          if(level == 0,
            do: dgettext("ui", "Truco"),
            else: dgettext("ui", "Nivel %{level}", level: level)
          ),
          spell_kind(kind, icon, spell),
          damage(spell),
          concentration && dgettext("ui", "Concentración")
        ]),
      effect: excerpt(Catalog.spell_effect(data) || spell.effect),
      phrase:
        if(Map.get(data, :range) == "Self" or data.name in @untargeted,
          do: dgettext("ui", "Lanzo %{spell}", spell: label),
          else: dgettext("ui", "Lanzo %{spell} sobre", spell: label) <> " "
        ),
      reason: spell_reason(card, slots, level)
    }
  end

  defp spell_icon(name, _, _) when name in @healing, do: "heart"
  defp spell_icon(name, _, _) when name in @support, do: "shield"
  defp spell_icon(_, :attack, _), do: "fire"
  defp spell_icon(_, _, %{damage_type: type}) when type not in [nil, ""], do: "fire"
  defp spell_icon(_, _, _), do: "orb"

  defp spell_kind(:save, _, %{save_ability: ability}) when not is_nil(ability),
    do: dgettext("ui", "Salvación") <> " " <> Translations.ability_short(ability)

  defp spell_kind(kind, _, _) when kind in [:attack, :save],
    do: String.capitalize(Translations.kind(kind))

  defp spell_kind(_, "orb", %{dice: nil}), do: dgettext("ui", "Utilidad")
  defp spell_kind(_, _, _), do: dgettext("ui", "Automático")

  defp spell_reason(%{wild_shape: shape}, _, _) when not is_nil(shape),
    do: dgettext("ui", "Vuelve a tu forma original para lanzar conjuros.")

  defp spell_reason(%{raging: true}, _, _),
    do: dgettext("ui", "No puedes lanzar conjuros en Furia.")

  defp spell_reason(_, slots, level) when level > 0 and is_map(slots) do
    unless Enum.any?(slots, fn {tier, remaining} -> tier >= level and remaining > 0 end),
      do: dgettext("ui", "Sin casillas disponibles")
  end

  defp spell_reason(_, _, _), do: nil

  # SRD descriptions can run to several pages. Prefer complete sentences.
  defp excerpt(nil), do: nil

  defp excerpt(text) do
    text = String.replace(text, ~r/\s+/u, " ")

    case String.split_at(text, 220) do
      {all, ""} ->
        all

      {start, _} ->
        case Regex.run(~r/^(.{75,}[.!?])\s/u, start) do
          [_, sentence] -> sentence
          _ -> String.replace(start, ~r/\s+\S*$/u, "") <> "…"
        end
    end
  end

  def ability(id, label, state, spent, level) do
    {icon, action, rest, effect} = ability_info(id, level)

    %__MODULE__{
      label: label,
      icon: icon,
      meta: join([action_label(action), rest_label(rest)]),
      effect: effect,
      state: state,
      reason: if(spent, do: dgettext("ui", "Ya gastado. Descansa para recuperarlo.")),
      phrase: ability_phrase(id, label)
    }
  end

  defp action_label(:action), do: dgettext("ui", "Acción")
  defp action_label(:bonus), do: dgettext("ui", "Acción adicional")
  defp action_label(:extra), do: dgettext("ui", "Acción extra")
  defp action_label(:automatic), do: dgettext("ui", "Automático")
  defp action_label(:exploration), do: dgettext("ui", "Fuera de combate")

  defp rest_label(:short), do: dgettext("ui", "Descanso corto o largo")
  defp rest_label(:long), do: dgettext("ui", "Descanso largo")

  defp ability_info("second-wind", level),
    do: {"heart", :bonus, :short, dgettext("ui", "Recuperas 1d10 + %{level} PG.", level: level)}

  defp ability_info("action-surge", _),
    do:
      {"swords", :extra, :short,
       dgettext("ui", "Puedes volver a realizar la acción de ataque en el mismo turno.")}

  defp ability_info("indomitable", _),
    do:
      {"shield", :automatic, :long,
       dgettext("ui", "Repites una salvación fallida y debes usar el nuevo resultado.")}

  defp ability_info(:rage, level),
    do:
      {"fire", :bonus, :long,
       dgettext(
         "ui",
         "Sumas +%{bonus} al daño cuerpo a cuerpo y resistes el daño físico. Pierdes la concentración.",
         bonus: Progression.rage_damage(level)
       )}

  defp ability_info("channel-divinity", _),
    do:
      {"orb", :action, :short,
       dgettext(
         "ui",
         "Expulsas a los no muertos. Los que fallen su salvación de Sabiduría quedan asustados."
       )}

  defp ability_info("arcane-recovery", _),
    do:
      {"book", :exploration, :long,
       dgettext(
         "ui",
         "Recuperas casillas gastadas de nivel 5 o inferior. La suma de sus niveles no puede superar la mitad de tu nivel, redondeada hacia arriba."
       )}

  defp ability_info("breath-weapon", level),
    do:
      {"fire", :action, :short,
       dgettext(
         "ui",
         "Exhalas fuego e infliges %{dice} de daño. Una salvación de Destreza lo reduce a la mitad.",
         dice: Progression.breath_dice(level)
       )}

  defp ability_info("relentless-endurance", _),
    do:
      {"shield", :automatic, :long,
       dgettext("ui", "Si el daño te deja a 0 PG sin matarte, te quedas con 1 PG.")}

  defp ability_info(:ki, _),
    do:
      {"orb", :bonus, :short,
       dgettext("ui", "Gastas 1 punto de ki para dar dos golpes sin armas con Ráfaga de golpes.")}

  defp ability_info(:sorcery_points, _),
    do:
      {"orb", :bonus, :long,
       dgettext(
         "ui",
         "Conviertes puntos de hechicería en casillas de conjuro o una casilla en puntos."
       )}

  defp ability_info(:lay_on_hands_pool, _),
    do:
      {"heart", :action, :long,
       dgettext(
         "ui",
         "Al tocar a una criatura le devuelves 1 PG por cada punto que gastes de tu reserva."
       )}

  defp ability_info(:divine_sense_uses, _),
    do:
      {"eye", :action, :long,
       dgettext("ui", "Detectas la presencia de celestiales, infernales y no muertos cercanos.")}

  defp ability_info(:bardic_inspiration_uses, level),
    do:
      {"quill", :bonus, if(level >= 5, do: :short, else: :long),
       dgettext(
         "ui",
         "Otorgas 1d6 a una criatura para su próxima tirada de ataque, prueba o salvación."
       )}

  defp ability_info(:wild_shape_uses, _),
    do:
      {"boot", :action, :short,
       dgettext(
         "ui",
         "Adoptas la forma y los PG de una bestia. No puedes lanzar conjuros hasta volver a tu forma original."
       )}

  defp ability_phrase(:rage, _), do: dgettext("ui", "Entro en Furia")

  defp ability_phrase(:lay_on_hands_pool, label),
    do: dgettext("ui", "Uso %{name} sobre", name: label) <> " "

  defp ability_phrase(:bardic_inspiration_uses, label),
    do: dgettext("ui", "Doy %{name} a", name: label) <> " "

  defp ability_phrase("breath-weapon", label),
    do: dgettext("ui", "Uso %{name} contra", name: label) <> " "

  defp ability_phrase(_, label), do: use_phrase(label)

  defp use_phrase(label), do: dgettext("ui", "Uso %{name}", name: label)
  defp join(fields), do: fields |> Enum.reject(&(&1 in [nil, false, ""])) |> Enum.join(" · ")
end
