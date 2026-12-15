defmodule Dragonex.ThrownWeaponTest do
  use ExUnit.Case, async: true

  alias Dragonex.{Actions, Archetypes, Character, Tools, World}

  defp world(actor, conditions) do
    target =
      Character.new(name: "T", hp: 50, max_hp: 50, ac: 14, side: "enemy", conditions: conditions)

    World.new(
      characters: %{actor.name => actor, "T" => target},
      phase: :combat,
      current_combatant: actor.name
    )
  end

  defp attack(actor, weapon, distance, rolls, conditions \\ [], mode \\ :normal) do
    before = world(actor, conditions)
    Process.put(:rolls, rolls)

    roller = fn sides ->
      [{^sides, value} | rest] = Process.get(:rolls)
      Process.put(:rolls, rest)
      value
    end

    case Actions.attack(before, actor.name, "T", weapon, roller, mode, nil, distance) do
      {:ok, msg, change} ->
        assert {:ok, after_attack} = change.(before)
        assert Process.get(:rolls) == []
        {msg, after_attack}

      {:error, _} = error ->
        error
    end
  end

  test "a javelin uses STR and Dueling at 30 ft, with disadvantage from 31 to 120" do
    fighter = Archetypes.fighter()
    {msg, w} = attack(fighter, "jabalina", 30, [{20, 9}, {6, 4}])
    assert msg =~ "30 pies"
    assert w.characters["T"].hp == 41
    assert w.melee_contacts == []

    for distance <- [31, 120] do
      {_, w} = attack(fighter, "javelin", distance, [{20, 15}, {20, 8}])
      assert w.characters["T"].hp == 50
    end

    for distance <- [0, -1, 121] do
      assert {:error, msg} = attack(fighter, "javelin", distance, [])
      assert msg =~ "120"
    end

    assert {:error, _} = attack(fighter, "longsword", 10, [])
  end

  test "a thrown melee weapon uses ranged conditions and cannot trigger melee riders" do
    fighter = %{
      Archetypes.fighter()
      | race: "half-orc",
        raging: true,
        reckless: true,
        class: "paladin",
        smite_slot: 1
    }

    {_, w} = attack(fighter, "javelin", 15, [{20, 15}, {20, 8}], ["prone"])
    assert w.characters["T"].hp == 50

    {msg, w} = attack(fighter, "javelin", 15, [{20, 15}, {20, 8}, {6, 4}], ["paralyzed"])
    refute msg =~ "CRÍTICO"
    assert w.characters["T"].hp == 41
    assert w.characters["Thane"].smite_slot == 1

    {_, w} = attack(fighter, "javelin", 15, [{20, 20}, {6, 4}, {6, 5}])
    assert w.characters["T"].hp == 36
    {_, w} = attack(%{fighter | fighting_style: "archery"}, "javelin", 15, [{20, 8}])
    assert w.characters["T"].hp == 50
  end

  test "the dagger in inventory retains finesse and qualifies for Sneak Attack when thrown" do
    vex = Archetypes.rogue()
    {msg, w} = attack(vex, "daga", 20, [{20, 10}, {20, 11}, {4, 3}, {6, 4}], [], :advantage)
    assert msg =~ "4 sneak"
    assert w.characters["T"].hp == 40
    assert w.melee_contacts == []
    # Long range cancels advantage. Strength also works for a finesse dagger.
    {_, w} = attack(%{vex | str: 18}, "dagger", 60, [{20, 8}, {4, 3}], [], :advantage)
    assert w.characters["T"].hp == 43
    assert {:error, _} = attack(vex, "dagger", 61, [])

    rogue = %{vex | weapons: Archetypes.fighter().weapons}
    {msg, _w} = attack(rogue, "javelin", 30, [{20, 15}, {20, 10}, {6, 4}], [], :advantage)
    refute msg =~ "sneak"
  end

  test "both attack tools advertise an optional nullable distance" do
    for name <- ["make_attack", "action_surge"] do
      schema = Enum.find(Tools.agent_tools(), &(&1.name == name)).parameters_json_schema
      assert schema.properties["throw_distance_ft"].type == ["integer", "null"]
      refute "throw_distance_ft" in schema.required
    end
  end
end
