defmodule Dragonex.WornPartyRespiteTest do
  # r4 audit: hurt parties kept meeting new threats and nobody ever rested.
  use ExUnit.Case, async: true

  alias Dragonex.{Archetypes, Monsters, PCAgent, World}
  alias Dragonex.Game.Instructions
  alias Dragonex.Rules.Encounter

  defp party(thane_hp) do
    thane = %{Archetypes.fighter() | hp: thane_hp}
    lyra = %{Archetypes.wizard() | hp: 2}
    {thane, World.new(characters: %{"Thane" => thane, "Lyra" => lyra}, phase: :exploration)}
  end

  test "a badly hurt party out of danger gets a respite note for the DM and the companions" do
    {thane, world} = party(3)
    assert {:worn, %{hp: 5, max: max}} = Encounter.party_strain(world)

    assert max > 5
    note = Instructions.worn_party_note(world)
    lyra = world.characters["Lyra"]

    assert note =~
             "GRUPO MALHERIDO (Lyra 2/#{lyra.max_hp}, Thane 3/#{thane.max_hp} PG)"

    assert note =~ "rest_party"
    refute note =~ "advance_time"
    refute note =~ "Llevas"

    assert PCAgent.instruction("Thane", thane, world) =~ "proponer un descanso corto"
  end

  test "a healthy party, or one still facing hostiles, gets no respite note" do
    {thane, healthy} = party(12)
    healthy = put_in(healthy.characters["Lyra"].hp, healthy.characters["Lyra"].max_hp)
    assert Encounter.party_strain(healthy) == :ok
    assert Instructions.worn_party_note(healthy) == ""
    refute PCAgent.instruction("Thane", thane, healthy) =~ "descanso corto"

    {_, hurt} = party(3)
    goblin = Monsters.goblin(name: "g1")
    threatened = put_in(hurt.characters["g1"], goblin)
    assert Instructions.worn_party_note(threatened) == ""
  end

  test "one PC barely back on their feet already counts as worn" do
    # r8 crypt: Vex woke at 1/10 and a skeleton was spawned on her next beat.
    {_, world} = party(12)
    world = put_in(world.characters["Lyra"].hp, world.characters["Lyra"].max_hp)
    assert Encounter.party_strain(world) == :ok

    vex = %{Archetypes.rogue() | hp: 1}
    assert {:worn, _} = Encounter.party_strain(put_in(world.characters["Vex"], vex))
  end

  test "one PC at half HP with a hit die left gets the short-rest reminder only (r11 F)" do
    {_, world} = party(12)
    # From level 3 on, half HP is hurt, not fragile (r12: levels 1-2 are).
    world = put_in(world.characters["Lyra"].level, 3)
    lyra = world.characters["Lyra"]
    world = put_in(world.characters["Lyra"].hp, div(lyra.max_hp, 2))
    assert Encounter.party_strain(world) == :ok

    note = Instructions.worn_party_note(world)
    assert note =~ "PJ HERIDOS (Lyra #{div(lyra.max_hp, 2)}/#{lyra.max_hp})"
    assert note =~ "rest_party"
    refute note =~ "GRUPO MALHERIDO"

    spent = put_in(world.rest_state, %{"Lyra" => %{"hit_dice_used" => lyra.level}})
    assert Instructions.worn_party_note(spent) == ""
  end

  test "a level 1-2 PC at half HP already counts as worn (r12 B: massive damage)" do
    {_, world} = party(12)
    lyra = world.characters["Lyra"]
    assert lyra.level <= 2
    world = put_in(world.characters["Lyra"].hp, div(lyra.max_hp, 2))
    assert {:worn, _} = Encounter.party_strain(world)
    assert Instructions.worn_party_note(world) =~ "GRUPO MALHERIDO"
  end

  test "the note names the fragile PC, not the party total, and escalates after 3 turns (r16 F)" do
    {_, world} = party(12)
    world = put_in(world.characters["Lyra"].hp, world.characters["Lyra"].max_hp)
    vex = %{Archetypes.rogue() | hp: 4, max_hp: 10}
    world = put_in(world.characters["Vex"], vex)

    assert {:worn, %{fragile: ["Vex 4/10"]}} = Encounter.party_strain(world)
    note = Instructions.worn_party_note(world, streak: 3)
    assert note =~ "GRUPO MALHERIDO (Vex 4/10 PG)"
    refute note =~ "Llevas"

    escalated = Instructions.worn_party_note(world, streak: 4)
    assert escalated =~ "Llevas 4 turnos"
    assert escalated =~ "preguntando directamente al jugador humano"

    assert PCAgent.instruction("Thane", world.characters["Thane"], world) =~
             "pregunta directa al resto del grupo"
  end
end
