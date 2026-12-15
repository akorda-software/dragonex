defmodule Dragonex.SurpriseTest do
  @moduledoc "Sorpresa 5e (r9 F-4): el sorprendido pierde su turno del primer asalto."
  use ExUnit.Case, async: true

  alias Dragonex.{Actions, Archetypes, Brief, Monsters, World}
  alias Dragonex.Game.Combat

  defp world do
    Enum.reduce([Archetypes.rogue(), Monsters.goblin(), Monsters.wolf()], World.new(), fn c, w ->
      {:ok, w} = World.add_character(c).(w)
      w
    end)
  end

  defp roller(_sides), do: 10

  test "los sorprendidos empiezan el asalto como si ya hubieran actuado y no pueden actuar" do
    {:ok, msg, change} = Actions.initiative(world(), &roller/1, nil, ["goblin"])
    assert msg =~ "Sorprendidos: goblin"
    {:ok, w} = change.(world())

    assert MapSet.member?(w.acted_this_round, "goblin")
    assert {:error, "goblin está sorprendido" <> _} = World.validate_actor(w, "goblin")
    refute Combat.next_main_combatant(w) == "goblin"
    refute World.first_ready(w) == "goblin"

    {:ok, w2} = World.next_round().(w)
    assert World.validate_actor(w2, "goblin") == :ok
    refute MapSet.member?(w2.acted_this_round, "goblin")
  end

  test "el brief del DM no le da el turno a un sorprendido que encabeza la iniciativa" do
    {:ok, w} = World.begin_combat(["goblin", "Vex", "wolf"], ["goblin"]).(world())
    brief = Brief.world_brief(w, "dm", "dm")
    refute brief =~ "actúa por: goblin"
    assert brief =~ "abre Vex"
  end

  test "nombres desconocidos o todos sorprendidos se rechazan" do
    assert {:error, msg} = Actions.initiative(world(), &roller/1, nil, ["Ogro"])
    assert msg =~ "No pueden quedar sorprendidos Ogro"

    assert {:error, msg} =
             Actions.initiative(world(), &roller/1, nil, ["goblin", "wolf", "Vex"])

    assert msg =~ "todo el mundo"
  end

  test "cerrar el combate retira la sorpresa" do
    {:ok, w} = World.begin_combat(["goblin", "Vex", "wolf"], ["goblin"]).(world())
    {:ok, w} = World.end_combat().(w)
    assert World.validate_actor(w, "goblin") == :ok
  end
end
