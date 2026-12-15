defmodule Dragonex.StealthHiddenTest do
  @moduledoc """
  r10 B #51→#69: a Stealth success «unseen» had no effect. A Stealth check
  that succeeds and beats the enemies' passive Perception hides the PC.
  """

  use ExUnit.Case, async: true

  alias Dragonex.{Actions, Archetypes, Monsters, World}

  defp world(extra \\ []) do
    rogue = Archetypes.rogue()

    Enum.reduce([rogue | extra], World.new(), fn c, w ->
      {:ok, w} = World.add_character(c).(w)
      w
    end)
  end

  defp hidden?(w, name), do: World.has_condition?(w, name, "hidden")

  test "a stealth success over the enemies' passive Perception hides the PC" do
    w = world([Monsters.goblin(name: "Goblin")])
    name = Archetypes.rogue().name

    assert {:ok, msg, change} =
             Actions.check(w, name, "stealth", 10, false, Dragonex.Dice.always(15))

    {:ok, w2} = change.(w)
    assert hidden?(w2, name)
    assert msg =~ "oculto"
  end

  test "a failure, or a success below the passive Perception, does not hide" do
    w = world([Monsters.goblin(name: "Goblin")])
    name = Archetypes.rogue().name

    {:ok, _, change} = Actions.check(w, name, "stealth", 25, false, Dragonex.Dice.always(2))
    {:ok, w2} = change.(w)
    refute hidden?(w2, name)

    # DC 3 passes with a 1 on the die, but the total stays under the goblin's
    # passive Perception.
    {:ok, _, change} = Actions.check(w, name, "stealth", 3, false, Dragonex.Dice.always(1))
    {:ok, w3} = change.(w)
    refute hidden?(w3, name)
  end

  test "other skills do not hide" do
    w = world()
    name = Archetypes.rogue().name
    {:ok, _, change} = Actions.check(w, name, "perception", 5, false, Dragonex.Dice.always(15))
    {:ok, w2} = change.(w)
    refute hidden?(w2, name)
  end

  test "with no hostile present a stealth success hides from nobody (r13 B #221)" do
    w = world()
    name = Archetypes.rogue().name

    assert {:ok, _msg, change} =
             Actions.check(w, name, "stealth", 10, false, Dragonex.Dice.always(19))

    {:ok, w2} = change.(w)
    refute hidden?(w2, name)
  end

  test "each combat counts its own rounds" do
    w = world([Monsters.goblin(name: "Goblin")])
    name = Archetypes.rogue().name
    w = %{w | round: 4}

    {:ok, w2} = World.begin_combat([name, "Goblin"]).(w)
    assert w2.round == 1

    # r14 D-13: exploration after a fight does not keep showing «ronda 2».
    {:ok, w3} = World.end_combat().(%{w2 | round: 2})
    assert w3.round == 1
    assert w3.phase == :exploration
  end
end
