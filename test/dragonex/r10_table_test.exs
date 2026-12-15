defmodule Dragonex.R10TableTest do
  @moduledoc """
  r10 table fixes: a short rest at full HP spends no hit die by default, and
  the kobold and wolf carry their SRD numbers (5 HP; bite +4, 2d4 + 2).
  """

  use ExUnit.Case, async: true

  alias Dragonex.{Actions, Character, Monsters, World}
  alias Dragonex.Rules.Combat

  defp fighter(hp) do
    Character.new(
      name: "hero",
      class: "fighter",
      hp: hp,
      max_hp: 12,
      ac: 16,
      str: 16,
      dex: 12,
      con: 14,
      int: 10,
      wis: 10,
      cha: 10,
      side: "pc"
    )
  end

  defp world(c) do
    {:ok, w} = World.add_character(c).(World.new())
    w
  end

  test "an unhurt PC's short rest keeps its hit dice" do
    w = world(fighter(12))
    before = Dragonex.Rest.remaining(w, "hero")

    assert {:ok, _msg, change} = Actions.short_rest(w, "hero", Dragonex.Dice.always(6))
    {:ok, w2} = change.(w)

    assert Dragonex.Rest.remaining(w2, "hero") == before
    assert w2.characters["hero"].hp == 12
  end

  test "a hurt PC's short rest still spends one die by default" do
    w = world(fighter(5))
    before = Dragonex.Rest.remaining(w, "hero")

    assert {:ok, _msg, change} = Actions.short_rest(w, "hero", Dragonex.Dice.always(6))
    {:ok, w2} = change.(w)

    assert Dragonex.Rest.remaining(w2, "hero") == before - 1
  end

  test "kobold has 5 HP" do
    k = Monsters.kobold()
    assert {k.hp, k.max_hp} == {5, 5}
  end

  test "wolf bite: +4 to hit and 2d4 + 2" do
    wolf = Monsters.wolf()
    [bite] = wolf.weapons

    assert {:miss, 10, 14, _} =
             Combat.attack_roll_tagged(wolf, bite, 30, Dragonex.Dice.always(10))

    assert Combat.damage_roll(wolf, bite, :hit, Dragonex.Dice.always(1)) == 4
  end
end
