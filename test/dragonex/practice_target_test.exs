defmodule Dragonex.PracticeTargetTest do
  # r4 arena: training dummies rolled initiative and took combat turns.
  use ExUnit.Case, async: true

  alias Dragonex.{Actions, Archetypes, Monsters, World}

  defp world(chars),
    do: World.new(characters: Map.new(chars, &{&1.name, &1}), phase: :exploration)

  defp roller(n), do: fn _ -> n end

  test "practice targets are inert, never hostile and refuse initiative on their own" do
    dummy = Monsters.training_dummy(name: "maniquí1")
    target = Monsters.archery_target(name: "diana1")
    assert World.inert?(dummy) and World.inert?(target)
    refute World.inert?(Monsters.goblin(name: "g1"))
    refute World.inert?(Archetypes.fighter())

    w = world([Archetypes.fighter(), dummy, target])
    refute World.has_living_enemies?(w)

    assert {:error, msg} = Actions.initiative(w, roller(10))
    assert msg =~ "diana1, maniquí1: son blancos de práctica y no luchan"

    assert {:ok, _msg, _change} =
             Actions.attack(w, "Thane", "maniquí1", "longsword", roller(15))
  end

  test "a real fight leaves the practice targets out of the turn order" do
    w =
      world([
        Archetypes.fighter(),
        Monsters.training_dummy(name: "maniquí1"),
        Monsters.goblin(name: "g1")
      ])

    assert {:ok, _msg, change} = Actions.initiative(w, roller(10))
    {:ok, fighting} = change.(w)
    refute "maniquí1" in fighting.initiative_order
    assert World.combat_cycle(fighting) |> Enum.sort() == ["Thane", "g1"]

    beaten = put_in(fighting.characters["g1"].hp, 0)
    assert World.combat_over?(beaten)
  end
end
