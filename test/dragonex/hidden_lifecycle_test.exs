defmodule Dragonex.HiddenLifecycleTest do
  # r12 B-3: «hidden» outlived its fight and gave no disadvantage to attackers.
  use ExUnit.Case, async: true
  alias Dragonex.{Archetypes, Character, Monsters, World}
  alias Dragonex.Rules.Conditions

  defp world do
    [Archetypes.rogue(), Monsters.goblin(name: "Goblin")]
    |> Enum.reduce(World.new(phase: :combat), fn c, w ->
      {:ok, w} = World.add_character(c).(w)
      w
    end)
  end

  test "attacks against a hidden creature have disadvantage" do
    {:ok, w} = World.apply_condition("Vex", "hidden").(world())
    assert Conditions.attack_mode(w.characters["Goblin"], w.characters["Vex"]) == :disadvantage
  end

  test "hiding ends with the fight" do
    {:ok, w} = World.apply_condition("Vex", "hidden").(world())
    {:ok, w} = World.end_combat().(w)
    refute "hidden" in Character.condition_names(w.characters["Vex"])
  end
end
