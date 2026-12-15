defmodule Dragonex.EncounterBudgetTest do
  use ExUnit.Case, async: true

  alias Dragonex.{Archetypes, Monsters, World}
  alias Dragonex.Rules.Encounter

  defp add(world, change) do
    {:ok, next} = change.(world)
    next
  end

  defp party, do: [Archetypes.fighter(), Archetypes.rogue(), Archetypes.wizard()]

  defp world(creatures),
    do: Enum.reduce(party() ++ creatures, World.new(), &add(&2, World.add_character(&1)))

  test "spawned creatures are recognised by their bestiary stats" do
    assert Monsters.kind_of(Monsters.orc(name: "Orco jefe")) == "orc"
    assert Monsters.kind_of(Monsters.giant_rat(name: "Rata gigante 1")) == "giant_rat"
    assert Monsters.kind_of(Archetypes.fighter()) == nil
  end

  test "a level-1 party of three takes the scenario fights, not a pile of orcs and wolves" do
    assert :ok == Encounter.check(world([]), "skeleton")
    assert :ok == Encounter.check(world([Monsters.skeleton(name: "s1")]), "skeleton")
    assert :ok == Encounter.check(world([Monsters.orc(name: "o1")]), "goblin")

    # r14 B: two orcs wiped the party in three rounds.
    assert {:over, %{load: 300, budget: 225, count: 2}} =
             Encounter.check(world([Monsters.orc(name: "o1")]), "orc")

    skeletons = [Monsters.skeleton(name: "s1"), Monsters.skeleton(name: "s2")]
    assert {:over, %{count: 3}} = Encounter.check(world(skeletons), "skeleton")

    assert {:over, _} =
             Encounter.check(world([Monsters.wolf(name: "w1"), Monsters.wolf(name: "w2")]), "orc")
  end

  test "a lone skeleton is a light fight for a level-1 party of three (r14 C)" do
    assert Encounter.light?(world([Monsters.skeleton(name: "s1")]))
    refute Encounter.light?(world([Monsters.orc(name: "o1"), Monsters.goblin(name: "g1")]))
    refute Encounter.light?(world([]))
  end

  test "one strong foe is allowed alone, never with an escort; the fallen do not count" do
    assert :ok == Encounter.check(world([]), "ogre")
    assert Monsters.cr("ogre") == "2"
    assert {:over, _} = Encounter.check(world([Monsters.goblin(name: "g")]), "ogre")

    dead = [%{Monsters.orc(name: "o1") | hp: 0}, %{Monsters.orc(name: "o2") | hp: 0}]
    assert :ok == Encounter.check(world(dead), "orc")
  end

  test "a lone creature beyond average level + 1 is over budget" do
    low = Enum.map(party(), &%{&1 | level: 1})
    w = Enum.reduce(low, World.new(), &add(&2, World.add_character(&1)))
    assert :ok == Encounter.check(w, "ogre")

    # The same CR 2 ogre is fine alone at level 1, but two are a massacre.
    assert {:over, _} =
             Encounter.check(add(w, World.add_character(Monsters.ogre(name: "o1"))), "ogre")
  end

  test "a lone PC is budgeted as a three-PC table" do
    w = add(World.new(), World.add_character(Archetypes.fighter()))
    w = add(w, World.add_character(Monsters.goblin(name: "g1")))
    assert :ok == Encounter.check(w, "goblin")
  end

  test "a downed or badly hurt party gets a breather, and the dead do not count" do
    [thane, vex, lyra] = party()

    down =
      Enum.reduce([%{thane | hp: 0}, vex, lyra], World.new(), &add(&2, World.add_character(&1)))

    assert {:worn, _} = Encounter.check(down, "goblin")

    hurt =
      Enum.reduce(
        [%{thane | hp: 3}, %{vex | hp: 2}, lyra],
        World.new(),
        &add(&2, World.add_character(&1))
      )

    assert {:worn, %{hp: 12, max: 29}} = Encounter.check(hurt, "goblin")

    dead = %{thane | hp: 0, death_saves: %{successes: 0, fails: 3}}
    w = Enum.reduce([dead, vex, lyra], World.new(), &add(&2, World.add_character(&1)))
    assert :ok == Encounter.check(w, "goblin")
  end
end
