defmodule Dragonex.ObjectUtilitySpellTest do
  # r6 audit: Mage Hand on a bell was refused because the bell is not a
  # creature. Utility spells resolve against objects and places.
  use ExUnit.Case, async: true
  alias Dragonex.{Actions, Archetypes, I18n, World}

  setup do
    I18n.put_locale(:es)

    world =
      Enum.reduce([Archetypes.fighter(), Archetypes.wizard()], World.new(), fn c, w ->
        {:ok, w} = World.add_character(c).(w)
        w
      end)

    {:ok, world: world}
  end

  test "a utility cantrip resolves on an object without a roll", %{world: world} do
    assert {:ok, msg, change} =
             Actions.spell(world, "Lyra", "mage hand", "la campana", fn _ -> 10 end)

    assert msg == "Lyra conjura Mano de mago sobre la campana."
    assert {:ok, after_cast} = change.(world)
    assert after_cast == world
  end

  test "an attack spell still needs a creature in the scene", %{world: world} do
    assert {:error, msg} = Actions.spell(world, "Lyra", "firebolt", "la campana", fn _ -> 10 end)
    assert msg =~ "no existe el objetivo"
  end
end
