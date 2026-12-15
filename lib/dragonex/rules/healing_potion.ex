defmodule Dragonex.Rules.HealingPotion do
  @moduledoc "The four healing potions, including gear granted before consumables had effects."
  use Gettext, backend: Dragonex.Gettext

  alias Dragonex.{Character, Item, Text}
  alias Dragonex.Rules.Inventory

  @dice %{
    "potion of healing" => "2d4+2",
    "potion of greater healing" => "4d4+4",
    "potion of superior healing" => "8d4+8",
    "potion of supreme healing" => "10d4+20"
  }

  @tiers [{"greater", "mayor"}, {"superior", "superior"}, {"supreme", "suprema"}]
  @aliases for {en, es} <- @tiers,
               name <- [
                 "potion of #{en} healing",
                 "#{en} healing potion",
                 "potion of healing #{en}",
                 "pocion de curacion #{es}",
                 "pocion #{es} de curacion",
                 "pocion curativa #{es}",
                 "pocion de sanacion #{es}"
               ],
               into: %{},
               do: {name, "potion of #{en} healing"}

  defp normalize(name) when is_binary(name) and byte_size(name) <= 1024 do
    if String.valid?(name) do
      name
      |> Inventory.unlabeled()
      |> String.normalize(:nfd)
      |> String.downcase()
      |> String.replace(~r/\p{Mn}/u, "")
      |> String.replace(~r/[\s_()-]+/u, " ")
      |> String.trim()
    end
  end

  defp normalize(_), do: nil

  # A bare tier is a tool shorthand, never proof that an arbitrary item is a potion.
  def key(name) do
    case normalize(name) do
      tier when tier in ["standard", "normal"] -> "potion of healing"
      tier when tier in ["greater", "mayor"] -> "potion of greater healing"
      "superior" -> "potion of superior healing"
      tier when tier in ["supreme", "suprema"] -> "potion of supreme healing"
      normalized -> lookup(normalized)
    end
  end

  defp lookup(name)
       when name in [
              "potion of healing",
              "healing potion",
              "standard healing potion",
              "pocion de curacion",
              "pocion de curacion normal",
              "pocion curativa",
              "pocion de sanacion"
            ],
       do: "potion of healing"

  defp lookup(name), do: @aliases[name]

  def target(who, nil), do: who

  def target(who, name) when is_binary(name) do
    if String.downcase(String.trim(name)) == "self", do: who, else: name
  end

  def target(_who, name), do: name

  # Monsters have no death saves. A PC can still be helped at zero HP,
  # unless the regular healing check finds three failed death saves.
  def check_target(_actor, %Character{side: "enemy", hp: hp, name: name}) when hp <= 0,
    do:
      {:error, dgettext("engine", "%{target} está muerto; la curación no resucita", target: name)}

  def check_target(%Character{side: side}, %Character{side: side}), do: :ok

  def check_target(_, _),
    do:
      {:error, dgettext("engine", "Solo puedes usar la poción contigo o con un aliado presente.")}

  def stack_key(%Item{kind: kind, name: name, qty: qty})
      when kind in [:gear, :consumable] and is_integer(qty) and qty > 0,
      do: lookup(normalize(name))

  def stack_key(_), do: nil

  @doc "Healing roll for a canonical potion key, or nil for any other item."
  @spec dice(String.t() | nil) :: String.t() | nil
  def dice(key), do: @dice[key]

  def take(actor, item) do
    key = key(item)
    inventory = actor.inventory || []

    cond do
      is_nil(key) ->
        {:error,
         dgettext("engine", "Indica una poción de curación normal, mayor, superior o suprema.")}

      index = Enum.find_index(inventory, &(stack_key(&1) == key)) ->
        stack = Enum.at(inventory, index)

        remaining =
          if stack.qty == 1,
            do: List.delete_at(inventory, index),
            else: List.replace_at(inventory, index, %{stack | qty: stack.qty - 1})

        {:ok, Text.scrub(stack.name), @dice[key], remaining}

      true ->
        {:error,
         dgettext("engine", "%{who} no tiene esa poción de curación en su inventario.",
           who: actor.name
         )}
    end
  end
end
