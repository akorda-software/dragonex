defmodule DragonexWeb.GameLive.ConditionBadge do
  @moduledoc """
  Conditions and live postures shared by the sheets and the initiative tracker.
  Durations use adventure time. Sourced effects follow their caster's clock.
  """

  use Gettext, backend: Dragonex.Gettext

  alias Dragonex.{Character, I18n, MapUtil, Terms, WildShape, World}
  alias Dragonex.Rules.{Conditions, Guided}

  @flags ~w(raging inspired reckless uncanny_dodge concentrating wild_shape smite_slot stabilized temp_hp)
  @spell_labels %{
    "shield_of_faith" => "shield of faith",
    "shielded" => "shield",
    "mage_armor" => "mage armor",
    "faerie_fire" => "faerie fire",
    "guided" => "guiding bolt",
    "spiritual_weapon" => "spiritual weapon",
    "spirit_guardians" => "spirit guardians",
    "hunters_mark" => "hunter's mark"
  }

  def list(nil, _world), do: []

  def list(card, world) do
    # A living PC at zero HP is unconscious and prone even without saved entries.
    implicit = Conditions.names(card) -- Character.condition_names(card)
    entries = (card.conditions || []) ++ implicit ++ flags(card) ++ marks(card, world)

    for entry <- entries,
        key = Character.condition_name(entry),
        key != "guided" or is_nil(world) or Guided.active?(world, card),
        uniq: true do
      badge(key, if(is_map(entry), do: entry, else: %{}), card, world)
    end
  end

  defp flags(card) do
    for {flag, active} <- [
          {"raging", card.raging},
          {"inspired", card.inspired},
          {"reckless", card.reckless},
          {"uncanny_dodge", card.uncanny_dodge},
          {"concentrating", card.concentrating not in [nil, ""]},
          {"wild_shape", is_map(card.wild_shape)},
          {"smite_slot", is_integer(card.smite_slot)},
          {"stabilized", World.stable?(card)},
          {"temp_hp", (card.temp_hp || 0) > 0}
        ],
        active,
        do: flag
  end

  # Hunter's Mark only stores the quarry in the caster's concentration.
  defp marks(card, %World{} = world) do
    for {name, %{concentrating: "hunter's mark:" <> target}} <- world.characters,
        target == card.name,
        World.present?(world, name),
        do: %{condition: "hunters_mark", source: name, concentration: "hunter's mark"}
  end

  defp marks(_, _), do: []

  defp badge(key, entry, card, world) do
    {spell, source, target} = source(key, entry, card)
    duration = duration(world, card.name, key, spell, source, MapUtil.get(entry, :rounds_left))

    meta = if spell, do: [dgettext("ui", "Concentración"), Terms.spell(spell)], else: []
    meta = Enum.join(meta ++ List.wrap(duration), " · ")

    state =
      cond do
        target ->
          dgettext("ui", "Objetivo · %{name}", name: target)

        source && source != card.name ->
          dgettext("ui", "Origen · %{name}", name: source)

        key == "smite_slot" ->
          dgettext("ui", "Nivel %{level}", level: card.smite_slot)

        key == "dodging" and not Conditions.dodging?(card) ->
          dgettext("ui", "Sin efecto mientras estés incapacitado.")

        true ->
          nil
      end

    %{
      key: key,
      spell: spell,
      label: label(key, card, spell),
      meta: if(meta == "", do: dgettext("ui", "Estado"), else: meta),
      effect: effect(if(target, do: "hunters_mark", else: key)),
      state: state
    }
  end

  defp source("concentrating", _, %{concentrating: "hunter's mark:" <> target} = card),
    do: {"hunter's mark", card.name, target}

  defp source("concentrating", _, card), do: {card.concentrating, card.name, nil}

  defp source(key, entry, _) do
    source = MapUtil.get(entry, :source)
    spell = MapUtil.get(entry, :concentration)

    case source do
      "spirit_guardians:" <> name -> {"spirit guardians", name, nil}
      "hold_person:" <> name -> {spell, name, nil}
      "faerie_fire:" <> name -> {spell, name, nil}
      "sleep:" <> name -> {nil, name, nil}
      "charm_person:" <> name -> {nil, name, nil}
      name when is_binary(name) -> {spell, name, nil}
      _ -> {if(key == "spirit_guardians", do: "spirit guardians", else: spell), nil, nil}
    end
  end

  defp duration(_, _, _, _, _, rounds) when is_integer(rounds) and rounds > 0,
    do: dngettext("ui", "%{count} asalto", "%{count} asaltos", rounds)

  defp duration(%World{} = world, name, key, spell, source, _) do
    timer =
      case key do
        "stabilized" -> "stable_recovery"
        flag when flag in @flags -> flag
        condition -> "condition:" <> condition
      end

    own = get_in(world.effect_expiries, [name, timer])
    linked = spell && get_in(world.effect_expiries, [source || name, "concentrating"])

    case linked || own do
      deadline when is_integer(deadline) and deadline > world.elapsed_seconds ->
        seconds = deadline - world.elapsed_seconds

        [{div(seconds, 3600), "h"}, {div(rem(seconds, 3600), 60), "min"}, {rem(seconds, 60), "s"}]
        |> Enum.reject(fn {n, _} -> n == 0 end)
        |> Enum.map_join(" ", fn {n, unit} -> "#{n} #{unit}" end)

      _ ->
        nil
    end
  end

  defp duration(_, _, _, _, _, _), do: nil

  defp label("raging", _, _), do: dgettext("ui", "Furia")
  defp label("inspired", _, _), do: dgettext("ui", "Inspirado")
  defp label("reckless", _, _), do: dgettext("ui", "Temerario")
  defp label("uncanny_dodge", _, _), do: dgettext("ui", "Esquiva asombrosa")
  defp label("stabilized", _, _), do: dgettext("ui", "Estable")
  defp label("smite_slot", _, _), do: dgettext("ui", "Castigo divino")
  defp label("temp_hp", _, _), do: dgettext("ui", "PG temporales")
  defp label("surprised", _, _), do: dgettext("ui", "sorprendido")
  defp label("blessed", _, _), do: dgettext("ui", "bendecido")
  defp label("concentrating", _, spell), do: "◎ " <> Terms.spell(spell)

  defp label("wild_shape", card, _) do
    beast = card.wild_shape[:beast]

    name =
      if I18n.locale() == :es,
        do: WildShape.beast_name(beast),
        else: String.replace(beast || "beast", "_", " ")

    dgettext("ui", "Forma de %{beast}", beast: name)
  end

  defp label(key, _, _) when is_map_key(@spell_labels, key), do: Terms.spell(@spell_labels[key])
  defp label(key, _, _), do: Terms.condition(key)

  def effect(key) when key in ["poisoned", "frightened"],
    do: dgettext("ui", "Desventaja en ataques y pruebas de característica.")

  def effect("prone"),
    do:
      dgettext(
        "ui",
        "Atacas con desventaja. Los ataques contra ti tienen ventaja de cerca y desventaja a distancia."
      )

  def effect(key) when key in ["hidden", "invisible"],
    do: dgettext("ui", "Atacas con ventaja y te atacan con desventaja.")

  def effect("blinded"),
    do: dgettext("ui", "Atacas con desventaja y te atacan con ventaja.")

  def effect("deafened"),
    do: dgettext("ui", "No oyes y no puedes detectar amenazas por el sonido.")

  def effect("charmed"), do: dgettext("ui", "Atacas con desventaja a quien te hechizó.")
  def effect("grappled"), do: dgettext("ui", "Tu velocidad es 0 hasta que te sueltes.")

  def effect("incapacitated"),
    do: dgettext("ui", "No puedes actuar ni reaccionar y pierdes la concentración.")

  def effect("restrained"),
    do: dgettext("ui", "Desventaja en ataques y salvaciones de DES. Te atacan con ventaja.")

  def effect("exhaustion"),
    do:
      dgettext(
        "ui",
        "El cansancio dificulta las pruebas de característica desde el primer nivel."
      )

  def effect("diseased"),
    do:
      dgettext(
        "ui",
        "Los síntomas dependen de la enfermedad. Restablecimiento menor puede curarla."
      )

  def effect(key) when key in ["paralyzed", "unconscious"],
    do:
      dgettext(
        "ui",
        "No puedes actuar. Fallas salvaciones de FUE y DES. Los impactos cuerpo a cuerpo son críticos."
      )

  def effect(key) when key in ["stunned", "petrified"],
    do:
      dgettext(
        "ui",
        "No puedes actuar ni superar salvaciones de FUE o DES. Te atacan con ventaja."
      )

  def effect("surprised"),
    do:
      dgettext("ui", "Pierdes el primer turno y no puedes reaccionar hasta el siguiente asalto.")

  def effect("blessed"), do: dgettext("ui", "Sumas 1d4 a tus tiradas de ataque y salvación.")

  def effect("dodging"),
    do:
      dgettext(
        "ui",
        "Hasta tu próximo turno te atacan con desventaja y tienes ventaja en salvaciones de DES."
      )

  def effect("shield_of_faith"),
    do: dgettext("ui", "Obtienes +2 CA mientras dure la concentración.")

  def effect("shielded"),
    do: dgettext("ui", "Obtienes +5 CA hasta el inicio de tu próximo turno.")

  def effect("mage_armor"),
    do: dgettext("ui", "Sin armadura, tu CA base es como mínimo 13 + tu modificador de DES.")

  def effect("hunters_mark"),
    do:
      dgettext(
        "ui",
        "Quien mantiene la marca inflige 1d6 de daño adicional al impactar con un arma al objetivo marcado."
      )

  def effect("faerie_fire"),
    do: dgettext("ui", "El resplandor da ventaja a los ataques contra ti.")

  def effect("guided"),
    do:
      dgettext(
        "ui",
        "El próximo ataque contra ti tiene ventaja y consume la marca, acierte o falle."
      )

  def effect("spiritual_weapon"),
    do: dgettext("ui", "Puedes atacar con el arma espiritual como acción adicional.")

  def effect("spirit_guardians"),
    do:
      dgettext(
        "ui",
        "Al inicio de tu turno los espíritus dañan a tus enemigos. Una salvación de SAB reduce el daño a la mitad."
      )

  def effect("raging"),
    do:
      dgettext(
        "ui",
        "Resistes daño físico e infliges más daño cuerpo a cuerpo. No puedes lanzar conjuros."
      )

  def effect("reckless"),
    do:
      dgettext(
        "ui",
        "Tus ataques cuerpo a cuerpo con FUE tienen ventaja. También la tienen los ataques contra ti."
      )

  def effect("inspired"),
    do: dgettext("ui", "Sumas 1d6 a tu próxima tirada de ataque, prueba o salvación.")

  def effect("concentrating"),
    do:
      dgettext(
        "ui",
        "Al recibir daño debes superar una salvación de CON para mantener el conjuro."
      )

  def effect("uncanny_dodge"),
    do: dgettext("ui", "El próximo daño que recibas se reduce a la mitad.")

  def effect("stabilized"),
    do:
      dgettext(
        "ui",
        "Sigues a 0 PG sin tirar salvaciones de muerte. Si no sufres daño, recuperarás 1 PG."
      )

  def effect("wild_shape"),
    do:
      dgettext(
        "ui",
        "Usas los PG de la bestia y no puedes lanzar conjuros hasta volver a tu forma original."
      )

  def effect("smite_slot"),
    do:
      dgettext(
        "ui",
        "Tu próximo impacto cuerpo a cuerpo gasta una casilla para añadir daño radiante."
      )

  def effect("temp_hp"),
    do: dgettext("ui", "Absorben daño antes que tus PG normales y no se acumulan entre sí.")

  def effect(_), do: dgettext("ui", "El DM determina el efecto de este estado en la escena.")
end
