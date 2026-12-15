defmodule Dragonex.PartyDownTest do
  use ExUnit.Case, async: true

  alias Dragonex.{Archetypes, Monsters, World}
  alias Dragonex.Game.{Guardrails, Instructions}

  defp add(world, change) do
    {:ok, next} = change.(world)
    next
  end

  defp down(c, successes, fails),
    do: %{c | hp: 0, death_saves: %{successes: successes, fails: fails}}

  defp world(pcs) do
    Enum.reduce([Monsters.orc() | pcs], World.new(), &add(&2, World.add_character(&1)))
  end

  test "a party with every PC at 0 HP out of combat is down until the first stable PC wakes" do
    w =
      world([down(Archetypes.fighter(), 0, 3), down(Archetypes.rogue(), 3, 0)])
      |> Dragonex.WorldClock.track("Vex", "stable_recovery", 7200)
      |> Map.put(:elapsed_seconds, 54)

    assert World.party_down?(w)
    refute World.party_dead?(w)
    assert World.next_recovery(w) == {"Vex", 7146}

    instruction = Instructions.dm_party_down_instruction(w)
    assert instruction =~ "TODO EL GRUPO HA CAÍDO"
    assert instruction =~ "advance_time(7146)"
    assert instruction =~ "orc"
    assert instruction =~ "leave_scene"
  end

  test "a conscious PC, or combat, means the party is not down" do
    refute World.party_down?(world([Archetypes.fighter(), down(Archetypes.rogue(), 3, 0)]))

    w =
      world([down(Archetypes.fighter(), 3, 0)])
      |> add(World.begin_combat(["Thane", "orc"]))

    refute World.party_down?(w)
  end

  test "a dead party gets an epilogue, and the epilogue is detected after the last die" do
    w = world([down(Archetypes.fighter(), 0, 3), down(Archetypes.rogue(), 1, 3)])
    assert World.party_dead?(w)
    assert Instructions.dm_party_down_instruction(w) =~ "epílogo"

    killing = [
      %{seq: 1, type: :dice, actor: "dm", payload: %{}},
      %{seq: 2, type: :narration, actor: "dm", payload: %{"text" => "El hacha cae."}}
    ]

    refute Guardrails.epilogue_told?(killing)

    epilogue =
      killing ++
        [
          %{seq: 3, type: :turn, actor: "dm", payload: %{"kind" => "start"}},
          %{seq: 4, type: :narration, actor: "dm", payload: %{"text" => "El bosque calla."}}
        ]

    assert Guardrails.epilogue_told?(epilogue)
  end

  test "a stable PC leaves the combat cycle until healed; a dying one keeps its death-save turn" do
    w =
      world([down(Archetypes.fighter(), 3, 0), down(Archetypes.rogue(), 1, 0)])
      |> add(World.begin_combat(["Thane", "Vex", "orc"]))

    assert World.combat_cycle(w) == ["Vex", "orc"]

    healed = put_in(w.characters["Thane"].hp, 4)
    assert World.combat_cycle(healed) == ["Thane", "Vex", "orc"]
  end

  test "a stable PC with conscious companions and no hostiles reminds the DM how they wake" do
    pcs = [Archetypes.fighter(), down(Archetypes.rogue(), 3, 0)]

    calm =
      Enum.reduce(pcs, World.new(), &add(&2, World.add_character(&1)))
      |> Dragonex.WorldClock.track("Vex", "stable_recovery", 3600)

    note = Instructions.stable_pc_note(calm)
    assert note =~ "Vex sigue inconsciente pero estable"
    assert note =~ "3600 s" and note =~ "advance_time" and note =~ "rest_party"

    # Hostiles still around, or nobody stable: no note.
    assert Instructions.stable_pc_note(
             world(pcs)
             |> Dragonex.WorldClock.track("Vex", "stable_recovery", 3600)
           ) == ""

    assert Instructions.stable_pc_note(world([Archetypes.fighter()])) == ""
  end

  # r6 tavern: the human's rogue stayed stable for ~180 events while the DM
  # narrated a sunset without moving the clock.
  test "a stable human PC out of danger makes the DM advance the clock this turn" do
    pcs = [Archetypes.fighter(), down(Archetypes.rogue(), 3, 0)]

    calm =
      Enum.reduce(pcs, World.new(), &add(&2, World.add_character(&1)))
      |> Dragonex.WorldClock.track("Vex", "stable_recovery", 3600)

    instruction = Instructions.dm_human_stable_instruction(calm, ["Vex"])
    assert instruction =~ "AVANCE OBLIGATORIO: Vex está inconsciente pero estable"
    assert instruction =~ "advance_time(3600)"

    # An AI companion, or hostiles still present: no mandatory advance.
    assert Instructions.dm_human_stable_instruction(calm, ["Thane"]) == nil

    threatened =
      world(pcs) |> Dragonex.WorldClock.track("Vex", "stable_recovery", 3600)

    assert Instructions.dm_human_stable_instruction(threatened, ["Vex"]) == nil
  end
end
