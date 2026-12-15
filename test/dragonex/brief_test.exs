defmodule Dragonex.BriefTest do
  use ExUnit.Case, async: true

  alias Dragonex.{Archetypes, Brief, Monsters, World}

  defp party_world do
    World.new()
    |> then(fn w -> elem(World.add_character(Archetypes.fighter()).(w), 1) end)
    |> then(fn w -> elem(World.add_character(Archetypes.wizard()).(w), 1) end)
    |> then(fn w -> elem(World.add_character(Monsters.goblin()).(w), 1) end)
  end

  test "turnmaster_brief omits the intents block when empty" do
    brief = Brief.turnmaster_brief(party_world(), "dm", ["dm", "Thane", "Lyra"], %{})
    refute brief =~ "Intenciones humanas"
  end

  test "turnmaster_brief lists scrubbed pending human intents" do
    brief =
      Brief.turnmaster_brief(party_world(), "Thane", ["dm", "Thane", "Lyra"], %{
        "Lyra" => "me pongo delante del golpe"
      })

    assert brief =~ "Intenciones humanas pendientes:"
    assert brief =~ "Lyra"
    assert brief =~ "me pongo delante del golpe"
    refute brief =~ "Thane: «"
  end

  test "turnmaster_brief drops blank intents and truncates long ones" do
    long = String.duplicate("x", 250)

    brief =
      Brief.turnmaster_brief(party_world(), nil, ["Lyra"], %{
        "Lyra" => long,
        "Thane" => "   "
      })

    assert brief =~ "Lyra"
    assert brief =~ "…"
    refute brief =~ String.duplicate("x", 250)
    refute brief =~ "Thane: «"
  end

  test "a dead PC is named apart, not as a human waiting for input (r11 F)" do
    w = put_in(party_world().characters["Thane"].death_saves, %{successes: 0, fails: 3})
    w = put_in(w.characters["Thane"].hp, 0)
    brief = Brief.world_brief(w, "dm", "dm", %{"Thane" => :human, "Lyra" => :ai})

    assert brief =~ "Muertos: Thane"
    refute brief =~ "Thane son jugadores humanos"
    assert brief =~ "Lyra son PJ gestionados por IA"
  end

  test "world_brief tells the table a PC has darkvision (r11 C-4)" do
    brief = Brief.world_brief(party_world(), "dm")
    [lyra] = brief |> String.split("\n") |> Enum.filter(&String.starts_with?(&1, "- Lyra"))
    [thane] = brief |> String.split("\n") |> Enum.filter(&String.starts_with?(&1, "- Thane"))
    assert lyra =~ "Visión en la oscuridad 60 ft"
    refute thane =~ "Visión en la oscuridad"
  end
end
