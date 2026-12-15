defmodule Dragonex.DMTest do
  @moduledoc "The DM's world brief is deterministic and surfaces exactly what the LLM needs."

  use ExUnit.Case, async: true

  alias Dragonex.{Archetypes, Brief, Character, Monsters, World}

  test "exploration brief flags the acting PC and shows the stats" do
    w =
      World.new()
      |> add(World.add_character(Archetypes.fighter()))
      |> add(World.add_character(Monsters.goblin()))

    brief = Brief.world_brief(w, "Thane")

    assert brief =~ "Exploración"
    assert brief =~ "Es el turno de Thane (jugador humano)"
    assert brief =~ "Thane (raza human/Humano, clase fighter/Guerrero, nivel 1, pc)"
    assert brief =~ "12/12 pg, CA 18"
    assert brief =~ "Armas: espada larga (longsword), jabalina (javelin)"
    assert String.contains?(brief, "<- ACTÚA AHORA")
  end

  test "combat brief shows the round, initiative and the DM's monster to act" do
    w =
      World.new()
      |> add(World.add_character(Archetypes.fighter()))
      |> add(World.add_character(Monsters.goblin()))
      |> add(World.begin_combat(["goblin", "Thane"]))

    brief = Brief.world_brief(w, "dm", "dm")

    assert brief =~ "Combate -- ronda 1"
    assert brief =~ "iniciativa: goblin -> Thane"
    assert brief =~ "Es TU turno (DM) -- actúa por: goblin."
    assert brief =~ "goblin (raza goblinoid, clase monster, nivel 1, enemy)"
  end

  test "out of combat the DM brief does not ask it to act for a practice dummy (r9)" do
    w =
      World.new()
      |> add(World.add_character(Archetypes.fighter()))
      |> add(World.add_character(Monsters.training_dummy(name: "maniquí1")))

    brief = Brief.world_brief(w, "dm", "dm")
    assert brief =~ "Es TU turno (DM)."
    refute brief =~ "actúa por: maniquí1"
  end

  test "when a PC opens the combat, the DM brief does not hand it the monsters" do
    w =
      World.new()
      |> add(World.add_character(Archetypes.fighter()))
      |> add(World.add_character(Monsters.goblin()))
      |> add(World.begin_combat(["Thane", "goblin"]))

    brief = Brief.world_brief(w, "dm", "dm")

    assert brief =~ "abre Thane"
    assert brief =~ "Ninguna criatura actúa hasta su turno de iniciativa."
    refute brief =~ "actúa por: goblin"
  end

  test "combat brief with current_combatant names only that monster" do
    w =
      World.new()
      |> add(World.add_character(Archetypes.fighter()))
      |> add(World.add_character(Monsters.goblin()))
      |> add(World.add_character(Monsters.orc()))
      |> add(World.begin_combat(["goblin", "orc", "Thane"]))

    w = %{w | current_combatant: "orc"}
    brief = Brief.world_brief(w, "dm", "dm")

    assert brief =~ "Es TU turno (DM) -- actúa por: orc."
    refute brief =~ "actúa por: goblin, orc"
    assert brief =~ "orc (raza humanoid, clase monster, nivel 1, enemy)"
    assert brief =~ "<- ACTÚA AHORA"
  end

  test "a downed character is flagged [DOWN]" do
    w =
      World.new()
      |> add(World.add_character(Archetypes.wizard()))
      |> add(World.add_character(Monsters.goblin()))

    %Character{} = lyra = w.characters["Lyra"]
    down = %Character{lyra | hp: 0}
    w = %{w | characters: Map.put(w.characters, "Lyra", down)}

    brief = Brief.world_brief(w, "Lyra")
    assert brief =~ "0/7 pg"
    assert brief =~ "[CAÍDO]"
  end

  test "a dead character (3 fails) is flagged [MUERTO], not [CAÍDO]" do
    w =
      World.new()
      |> add(World.add_character(Archetypes.wizard()))
      |> add(World.add_character(Monsters.goblin()))

    %Character{} = lyra = w.characters["Lyra"]

    dead = %Character{lyra | hp: 0, death_saves: %{successes: 0, fails: 3}}
    w = %{w | characters: Map.put(w.characters, "Lyra", dead)}

    brief = Brief.world_brief(w, "Lyra")
    assert brief =~ "[MUERTO]"
    refute brief =~ "[CAÍDO]"
  end

  test "a monster at 0 HP is flagged [MUERTO]: it has no death saves" do
    w =
      World.new()
      |> add(World.add_character(Archetypes.wizard()))
      |> add(World.add_character(Monsters.goblin()))

    %Character{} = goblin = w.characters["goblin"]
    w = %{w | characters: Map.put(w.characters, "goblin", %Character{goblin | hp: 0})}

    brief = Brief.world_brief(w, "dm", "dm")
    assert brief =~ ~r/goblin \(.*\[MUERTO\]/
    refute brief =~ "[CAÍDO]"
  end

  test "gear shows the table's word with the internal key for tool calls" do
    w =
      World.new()
      |> add(World.add_character(Archetypes.fighter()))

    brief = Brief.world_brief(w, "dm", "dm")
    assert brief =~ "espada larga (longsword)"
    assert brief =~ "Cota de malla (chain mail) ×1"
  end

  defp add(world, change) do
    {:ok, w} = change.(world)
    w
  end

  test "every DM tool can absorb an envelope retry plus an engine rejection (r10)" do
    budgets = Map.new(Dragonex.DM.tools(), &{to_string(&1.name), &1.max_retries})
    assert budgets["establish_fact"] >= 3
    assert Enum.all?(budgets, fn {_name, retries} -> retries >= 3 end)
  end
end
