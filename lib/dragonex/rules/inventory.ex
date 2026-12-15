defmodule Dragonex.Rules.Inventory do
  @moduledoc "Bounded descriptive gear stacks; no equipment or consumable effects."
  use Gettext, backend: Dragonex.Gettext
  alias Dragonex.{Item, Text}

  @max_name 160
  @max_quantity 9999
  @max_entries 80
  @max_counterparty 80
  def max_name, do: @max_name
  def max_quantity, do: @max_quantity
  def max_counterparty, do: @max_counterparty

  @doc "Stacks sharing one canonical name, including legacy duplicates and optionally equipment."
  def stacks(items, item, kind \\ :gear)

  def stacks(items, item, kind) when is_list(items) do
    key = key(item)

    Enum.filter(items, fn
      %Item{kind: type, name: name, qty: qty}
      when (kind == :all or type == kind) and is_integer(qty) and qty > 0 ->
        key(name) == key

      _ ->
        false
    end)
  end

  def stacks(_, _, _), do: []

  def counterparty(nil), do: {:ok, nil}

  def counterparty(value) when is_binary(value) and byte_size(value) <= 512 do
    if String.valid?(value) do
      clean =
        value
        |> String.normalize(:nfc)
        |> Text.scrub()
        |> String.replace(~r/\s+/u, " ")
        |> String.trim()

      if String.length(clean) in 1..@max_counterparty,
        do: {:ok, clean},
        else: invalid_counterparty()
    else
      invalid_counterparty()
    end
  end

  def counterparty(_), do: invalid_counterparty()

  defp invalid_counterparty do
    {:error,
     dgettext(
       "engine",
       "Indica un origen o destinatario de 1 a %{max} caracteres, o null si no se conoce.",
       max: @max_counterparty
     )}
  end

  @doc "Fingerprint of the actual world except owned quantities and review/checkpoint bookkeeping."
  def scene_fingerprint(world) do
    characters = Map.new(world.characters, fn {name, c} -> {name, %{c | inventory: []}} end)

    world
    |> Map.put(:characters, characters)
    |> Map.drop([:scene_refresh_pending, :actor_checkpoint])
    |> :erlang.term_to_binary([:deterministic])
    |> then(&:crypto.hash(:sha256, &1))
    |> Base.encode16(case: :lower)
  end

  @doc "The descriptive gear stack already holding `item`, or nil."
  def held(items, item) when is_list(items) do
    case Enum.find(items, &(key(&1.name) == key(item))) do
      %Item{kind: :gear, qty: qty} = stack when is_integer(qty) and qty > 0 -> stack
      _ -> nil
    end
  end

  def held(_, _), do: nil

  @doc "A weapon or armour entry with that name, which grant_item can only stack."
  def equipment(items, item) when is_list(items) do
    case Enum.find(items, &(key(&1.name) == key(item))) do
      %Item{kind: kind, qty: qty} = stack when kind != :gear and is_integer(qty) and qty > 0 ->
        stack

      _ ->
        nil
    end
  end

  def equipment(_, _), do: nil

  @doc """
  Grow a weapon or armour stack by a looted copy (r8 arena: Vex picked up a
  second dagger). It never equips, unequips or removes the weapon the sheet
  attacks with; only an explicitly additional grant reaches this.
  """
  def stack_equipment(items, item, quantity) when is_list(items) do
    with :ok <- quantity(quantity),
         index when is_integer(index) <- Enum.find_index(items, &(key(&1.name) == key(item))),
         %Item{kind: kind, qty: stock} = entry
         when kind != :gear and is_integer(stock) and stock + quantity <= @max_quantity <-
           Enum.at(items, index) do
      {:ok, List.replace_at(items, index, %{entry | qty: stock + quantity})}
    else
      {:error, _} = error ->
        error

      _ ->
        {:error, dgettext("engine", "La pila admite hasta %{max} unidades.", max: @max_quantity)}
    end
  end

  def key(value) do
    case name(value) do
      {:ok, clean} -> String.downcase(clean)
      _ -> value
    end
  end

  def change(items, item, quantity, operation) do
    with {:ok, name} <- name(item),
         :ok <- quantity(quantity),
         true <- is_list(items) do
      index = Enum.find_index(items, &(key(&1.name) == key(name)))
      update(items, index, name, quantity, operation)
    else
      false -> {:error, dgettext("engine", "Inventario sin registro válido.")}
      error -> error
    end
  end

  defp name(value) when is_binary(value) and byte_size(value) <= 1024 do
    if String.valid?(value) do
      clean =
        value
        |> String.normalize(:nfc)
        |> Text.scrub()
        |> String.replace(~r/\s+/u, " ")
        |> String.trim()
        |> unlabel()

      if String.length(clean) in 1..@max_name, do: {:ok, clean}, else: invalid_name()
    else
      invalid_name()
    end
  end

  defp name(_), do: invalid_name()

  @doc "«Espada larga (longsword)», as the brief shows it, stands for «longsword»."
  def unlabeled(name) when is_binary(name), do: name |> String.trim() |> unlabel()
  def unlabeled(name), do: name

  # The brief shows «Antorcha (torch)»; r9's DM copied that label into
  # remove_item/grant_item and duplicated a torch. A label that is exactly the
  # localized name of the key in parentheses stands for the key.
  defp unlabel(clean) do
    case Regex.run(~r/^(.+?)\s*\(([^()]{1,60})\)$/u, clean) do
      [_, label, inner] ->
        if letters(label) in localized_letters(String.trim(inner)),
          do: String.trim(inner),
          else: clean

      _ ->
        clean
    end
  end

  defp localized_letters(key) do
    lookup = String.downcase(key)

    for locale <- [:es, :en],
        label <- [
          Dragonex.Heroes.Translations.item(lookup, locale),
          Dragonex.Terms.weapon(lookup, locale),
          Dragonex.Terms.spell(lookup, locale)
        ],
        is_binary(label),
        do: letters(label)
  end

  defp letters(text), do: text |> String.downcase() |> String.replace(~r/[^\p{L}]/u, "")

  defp invalid_name,
    do:
      {:error,
       dgettext("engine", "El nombre del objeto debe tener entre 1 y %{max} caracteres.",
         max: @max_name
       )}

  defp quantity(q) when is_integer(q) and q in 1..@max_quantity, do: :ok

  defp quantity(_),
    do:
      {:error,
       dgettext("engine", "La cantidad debe ser un entero entre 1 y %{max}.", max: @max_quantity)}

  defp update(items, nil, name, quantity, :grant) when length(items) < @max_entries,
    do: {:ok, items ++ [%Item{name: name, qty: quantity, kind: :gear}]}

  defp update(_items, nil, _name, _quantity, :grant),
    do:
      {:error,
       dgettext("engine", "El inventario admite hasta %{max} entradas.", max: @max_entries)}

  defp update(_items, nil, _name, _quantity, :remove),
    do: {:error, dgettext("engine", "El personaje no tiene ese objeto en su inventario.")}

  defp update(items, index, _name, quantity, operation) do
    case Enum.at(items, index) do
      %Item{kind: :gear, qty: stock} = item when is_integer(stock) and stock > 0 ->
        total = if operation == :grant, do: stock + quantity, else: stock - quantity

        cond do
          total < 0 ->
            {:error,
             dgettext("engine", "Cantidad insuficiente: tiene %{stock} unidades.", stock: stock)}

          total > @max_quantity ->
            {:error,
             dgettext("engine", "La pila admite hasta %{max} unidades.", max: @max_quantity)}

          total == 0 ->
            {:ok, List.delete_at(items, index)}

          true ->
            {:ok, List.replace_at(items, index, %{item | qty: total})}
        end

      _ ->
        {:error,
         dgettext(
           "engine",
           "Esta herramienta solo modifica objetos descriptivos de equipo; no equipa ni retira armas o armaduras."
         )}
    end
  end
end
