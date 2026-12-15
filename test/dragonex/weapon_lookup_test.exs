defmodule Dragonex.WeaponLookupTest do
  @moduledoc """
  The model names a weapon in the table's language or by its SRD key, and a
  weapon carried in the inventory is usable: neither should bounce the attack.
  """
  use ExUnit.Case, async: false
  alias Dragonex.{Actions, Archetypes, Character, I18n, World}

  setup do
    on_exit(fn -> I18n.put_locale(:es) end)
  end

  defp world do
    rat = Character.new(name: "rata", class: "m", hp: 7, max_hp: 7, ac: 12, side: "enemy")

    Enum.reduce([Archetypes.rogue(), rat], World.new(), fn c, w ->
      {:ok, w} = World.add_character(c).(w)
      w
    end)
  end

  defp roller(20), do: 15
  defp roller(sides), do: sides

  test "a dagger carried in the inventory can attack, by SRD key or Spanish name" do
    I18n.put_locale(:es)

    for name <- ["dagger", "daga"] do
      assert {:ok, message, _change} = Actions.attack(world(), "Vex", "rata", name, &roller/1)
      assert message =~ "7 de daño perforante"
    end
  end

  test "a sheet weapon resolves by its localized name" do
    I18n.put_locale(:es)
    assert %{name: "shortsword"} = Actions.weapon_definition(world(), "Vex", "espada corta")
    assert %{name: "shortbow"} = Actions.weapon_definition(world(), "Vex", "arco corto")
  end

  test "a weapon the character does not carry is still rejected" do
    assert {:error, message} = Actions.attack(world(), "Vex", "rata", "greataxe", &roller/1)
    assert message =~ "greataxe"
  end
end
