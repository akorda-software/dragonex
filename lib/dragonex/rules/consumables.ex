defmodule Dragonex.Rules.Consumables do
  @moduledoc """
  What a PC's weapon attack uses up (5e): a thrown dagger
  «se clava en el barro» and stayed ×2 in the inventory; bows never spent an
  arrow.

    * Ammunition: every swing with a bow, crossbow, sling or blowgun spends one
      unit of its ammunition stack. Without ammunition the weapon cannot fire.
    * Thrown: the thrown weapon leaves the hand. One unit leaves the inventory
      stack; with no stack, the wielded weapon itself is gone until recovered
      (the DM can return it with `grant_item`).

  Only PCs: monster sheets carry no inventory.
  """

  use Gettext, backend: Dragonex.Gettext

  alias Dragonex.{Character, Item, Weapon}
  alias Dragonex.Heroes.{Equipment, Translations}
  alias Dragonex.Rules.Inventory

  @ammo %{
    "shortbow" => "arrows",
    "longbow" => "arrows",
    "light crossbow" => "bolts",
    "hand crossbow" => "bolts",
    "heavy crossbow" => "bolts",
    "sling" => "sling bullets",
    "blowgun" => "blowgun needles"
  }

  @doc "Ammunition key a weapon fires, or nil."
  @spec ammo_for(Weapon.t()) :: String.t() | nil
  def ammo_for(%Weapon{name: name}), do: Map.get(@ammo, String.downcase(name || ""))

  @doc "Units of `ammo` the character carries, summed over its gear stacks."
  @spec ammo_count(Character.t(), String.t()) :: non_neg_integer()
  def ammo_count(%Character{inventory: items}, ammo) when is_list(items),
    do: items |> Enum.filter(&ammo_stack?(&1, ammo)) |> Enum.map(& &1.qty) |> Enum.sum()

  def ammo_count(_, _), do: 0

  # The builder stores spare javelins, daggers and darts as plural gear.
  # A recovered thrown weapon also comes back through grant_item as gear.
  @thrown_names for name <- Map.keys(Equipment.weapons()),
                    Equipment.thrown_range(name) != nil,
                    label <- [name, String.downcase(Translations.weapon(name, :es))],
                    key <- [label, label <> "s"],
                    into: %{},
                    do: {key, name}

  def weapon_key(%Item{kind: kind, name: name, qty: qty})
      when kind in [:weapon, :gear, :ammo] and is_integer(qty) and qty > 0 do
    key = Inventory.key(name)
    @thrown_names[key] || if(kind == :weapon, do: key)
  end

  def weapon_key(_), do: nil

  @doc "Limit Extra Attack to the number of shots or throws the actor can actually pay for."
  def limit(%Character{side: "pc"} = c, weapon, true, count) do
    held = Enum.count(c.weapons || [], &(&1 == weapon))
    spare = for item <- c.inventory || [], weapon_key(item) == weapon.name, do: item.qty
    min(count, held + Enum.sum(spare))
  end

  def limit(%Character{side: "pc"} = c, weapon, false, count) do
    case ammo_for(weapon) do
      nil -> count
      ammo -> min(count, ammo_count(c, ammo))
    end
  end

  def limit(_, _, _, count), do: count

  @doc "Whether the attack can be made with what the PC carries."
  @spec check(Character.t(), Weapon.t(), boolean()) :: :ok | {:error, String.t()}
  def check(%Character{side: "pc"} = c, %Weapon{} = weapon, false) do
    case ammo_for(weapon) do
      nil ->
        :ok

      ammo ->
        if ammo_count(c, ammo) > 0,
          do: :ok,
          else:
            {:error,
             dgettext(
               "engine",
               "%{who} no tiene %{ammo} para %{weapon}: no puede disparar. Ataca con otra arma, o si en la ficción recoge munición, regístralo antes con grant_item.",
               who: c.name,
               ammo: String.downcase(Translations.item(ammo)),
               weapon: Dragonex.Terms.weapon(weapon.name)
             )}
    end
  end

  def check(_c, _weapon, _thrown?), do: :ok

  @doc "The character after `swings` attacks: ammunition spent or the thrown weapon gone."
  @spec spend(Character.t(), Weapon.t(), boolean(), pos_integer()) :: Character.t()
  def spend(%Character{side: "pc"} = c, %Weapon{} = weapon, true, swings) do
    Enum.reduce(1..swings, c, fn _, actor ->
      case Enum.find_index(actor.inventory || [], &(weapon_key(&1) == weapon.name)) do
        nil -> %{actor | weapons: List.delete(actor.weapons || [], weapon)}
        index -> %{actor | inventory: decrement(actor.inventory, index, 1)}
      end
    end)
  end

  def spend(%Character{side: "pc"} = c, %Weapon{} = weapon, false, swings) do
    case ammo_for(weapon) do
      nil -> c
      ammo -> %{c | inventory: spend_ammo(c.inventory || [], ammo, swings)}
    end
  end

  def spend(c, _weapon, _thrown?, _swings), do: c

  @doc "Short note for the attack message, or nil."
  @spec note(Character.t(), Weapon.t(), boolean()) :: String.t() | nil
  def note(%Character{side: "pc"} = c, %Weapon{} = weapon, false) do
    case ammo_for(weapon) do
      nil ->
        nil

      ammo ->
        dgettext("engine", "Quedan %{n} de %{ammo}.",
          n: ammo_count(c, ammo),
          ammo: String.downcase(Translations.item(ammo))
        )
    end
  end

  def note(%Character{side: "pc", name: who} = c, %Weapon{name: name} = weapon, true) do
    if limit(c, weapon, true, 1) == 0 do
      dgettext(
        "engine",
        "%{weapon} queda junto al blanco: %{who} ya no lo lleva hasta recogerlo (grant_item).",
        weapon: Dragonex.Terms.weapon(name),
        who: who
      )
    else
      dgettext("engine", "%{weapon} queda junto al blanco.", weapon: Dragonex.Terms.weapon(name))
    end
  end

  def note(_c, _weapon, _thrown?), do: nil

  defp spend_ammo(items, _ammo, 0), do: items

  defp spend_ammo(items, ammo, left) do
    case Enum.find_index(items, &ammo_stack?(&1, ammo)) do
      nil -> items
      index -> items |> decrement(index, 1) |> spend_ammo(ammo, left - 1)
    end
  end

  defp decrement(items, index, n) do
    case Enum.at(items, index) do
      %Item{qty: qty} when qty > n -> List.update_at(items, index, &%{&1 | qty: qty - n})
      _ -> List.delete_at(items, index)
    end
  end

  # «Flechas» granted in a Spanish table is the same stack as «arrows».
  defp ammo_stack?(%Item{kind: kind, name: name, qty: qty}, ammo)
       when kind in [:gear, :ammo] and is_integer(qty) and qty > 0 do
    key = Inventory.key(name)

    key == ammo or
      Enum.any?([:es, :en], &(String.downcase(Translations.item(ammo, &1)) == key))
  end

  defp ammo_stack?(_, _), do: false
end
