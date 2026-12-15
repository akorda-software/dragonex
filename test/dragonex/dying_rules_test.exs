defmodule Dragonex.DyingRulesTest do
  use ExUnit.Case, async: true

  alias Dragonex.{Actions, Archetypes, Monsters, World}
  alias Dragonex.Rules.Conditions

  defp downed(opts \\ []) do
    fighter = Archetypes.fighter()
    %{fighter | hp: 0, death_saves: Map.merge(%{successes: 0, fails: 0}, Map.new(opts))}
  end

  test "a dying PC counts as unconscious and prone without a recorded condition" do
    goblin = Monsters.goblin(name: "Goblin")
    pc = downed()

    assert "unconscious" in Conditions.names(pc) and "prone" in Conditions.names(pc)
    assert Conditions.attack_mode(goblin, pc) == :advantage
    assert Conditions.save_mode(pc, :dex) == :auto_fail
    # A dead PC is no longer a combatant; a conscious one is unaffected.
    refute "unconscious" in Conditions.names(downed(fails: 3))
    refute "unconscious" in Conditions.names(Archetypes.fighter())
    assert Conditions.attack_mode(goblin, Archetypes.fighter()) == :normal
  end

  test "massive damage kills a PC outright, at the drop or while already down" do
    pc = %{Archetypes.fighter() | hp: 4}
    max = pc.max_hp
    w = World.new(characters: %{"Thane" => pc})

    assert {:ok, survived} = World.apply_damage("Thane", 4 + max - 1).(w)
    refute World.dead?(survived, "Thane")
    assert survived.characters["Thane"].hp == 0

    assert {:ok, killed} = World.apply_damage("Thane", 4 + max).(w)
    assert World.dead?(killed, "Thane")
    assert Enum.any?(killed.log, fn {_, entry} -> entry =~ "muere en el acto" end)

    assert {:ok, again} = World.apply_damage("Thane", max).(survived)
    assert World.dead?(again, "Thane")
  end

  test "a dying PC keeps an initiative slot for death saves; stable and dead ones do not" do
    w =
      World.new(
        characters: %{
          "Thane" => downed(),
          "Lyra" => %{Archetypes.wizard() | hp: 0, death_saves: %{successes: 3, fails: 0}},
          "Vex" => %{Archetypes.fighter() | hp: 0, death_saves: %{successes: 0, fails: 3}},
          "Goblin" => Monsters.goblin(name: "Goblin")
        }
      )

    assert {:ok, _msg, change} = Actions.initiative(w, fn _ -> 10 end)
    assert {:ok, next} = change.(w)
    assert Enum.sort(next.initiative_order) == ["Goblin", "Thane"]
  end
end
