defmodule Dragonex.ThievesToolsCheckTest do
  use ExUnit.Case, async: true

  alias Dragonex.{Actions, Archetypes, World}

  defp world(c), do: World.new(characters: %{c.name => c})

  test "a rogue with thieves' tools adds DEX and proficiency" do
    vex = Archetypes.rogue()

    assert {:ok, message, _change} =
             Actions.check(world(vex), "Vex", "thieves_tools", 15, false, fn _ -> 10 end)

    assert message =~ "+3 (dex) + 2 (competencia) = 15"
  end

  test "without the tools there is nothing to roll" do
    vex = %{Archetypes.rogue() | inventory: []}

    assert {:error, message} =
             Actions.check(world(vex), "Vex", "ganzúas", 15, false, fn _ -> 10 end)

    assert message =~ "no lleva herramientas de ladrón"
  end
end
