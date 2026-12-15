defmodule Dragonex.CodecTest do
  @moduledoc """
  The codec is symmetric and JSON-safe. Round-trip every shape the world takes.
  """

  use ExUnit.Case, async: true

  alias Dragonex.{Archetypes, Character, Codec, Monsters, World}

  test "legacy sheets and world snapshots load current catalogue entries without rebuilding the hero" do
    alias Dragonex.Heroes.{Catalog, Draft, Spells}

    stored = %{
      "name" => "Reed",
      "race" => "Dark Elf (Drow)",
      "class" => "warlock",
      "hp" => 3,
      "level" => 4,
      "racial_traits" => ["drow_magic", "darkvision"],
      "background_feature" => "researcher",
      "concentrating" => "Hex",
      "spells" => [
        %{
          "name" => "Hex",
          "level" => 1,
          "kind" => "save",
          "save_ability" => "con",
          "casting_ability" => "cha",
          "dice" => "1d6",
          "damage_type" => "necrotic",
          "effect" => "Legacy description"
        }
      ]
    }

    sheet = Codec.decode_character(stored)
    assert Codec.decode(%{"characters" => %{"Reed" => stored}}).characters["Reed"] == sheet
    assert {sheet.hp, sheet.level} == {3, 4}
    assert sheet.race == "glassdeep elf"
    assert Catalog.race_label(stored["race"], :es) == "Elfo de las grutas de vidrio"
    assert sheet.racial_traits == ["glassdeep_charms", "darkvision"]
    assert sheet.background_feature == "index_of_embers"
    assert sheet.concentrating == "ash tithe"
    assert Catalog.race_label("Mediano Recio", :en) == "Brine Halfling"
    assert Spells.get("Rayo brujo").name == "storm stitch"
    assert [spell] = sheet.spells
    assert spell == Spells.to_character_spell(Spells.get("ash tithe"), :cha)
    assert Codec.decode_character(Codec.encode_character(sheet)) == sheet

    custom =
      stored
      |> update_in(
        ["spells", Access.at(0)],
        &Map.merge(&1, %{"dice" => "2d4", "effect" => "My spell"})
      )
      |> Codec.decode_character()

    assert custom.concentrating == "Hex"
    assert [%{name: "Hex", dice: "2d4", effect: "My spell"}] = custom.spells

    legacy = %{
      "race" => "elf",
      "subrace" => "dark elf",
      "background" => "sage",
      "spells" => ["Witch Bolt", "Chromatic Orb", "Tasha's Hideous Laughter", "custom_17"]
    }

    form = Draft.form_from_hero(%{draft: legacy}, sheet)
    assert {form.race, form.subrace, form.background} == {"elf", "glassdeep elf", "ash archivist"}
    assert form.spells == ["storm stitch", "shard chorus", "hideous laughter", "custom_17"]
    assert Spells.get("hideous laughter").source == :srd
  end

  describe "round-trip (encode -> decode)" do
    test "an empty world" do
      assert Codec.decode(Codec.encode(World.new())) == World.new()
    end

    test "initiative_scores round-trip through Actions.initiative, Codec and end_combat" do
      w =
        World.new()
        |> add(World.add_character(Archetypes.fighter()))
        |> add(World.add_character(Monsters.goblin()))

      {:ok, _msg, change} = Dragonex.Actions.initiative(w, fn _ -> 14 end)
      {:ok, combat} = change.(w)

      assert map_size(combat.initiative_scores) == 2

      assert combat.initiative_scores["Thane"] ==
               14 + Character.modifier(Archetypes.fighter(), :dex)

      assert combat.initiative_scores["goblin"] ==
               14 + Character.modifier(Monsters.goblin(), :dex)

      encoded = Codec.encode(combat)
      assert Codec.decode(encoded).initiative_scores == combat.initiative_scores
      # Legacy JSON without initiative_scores decodes safely to %{}.
      assert Codec.decode(Map.delete(encoded, "initiative_scores")).initiative_scores == %{}

      {:ok, ended} = World.end_combat().(combat)
      assert ended.initiative_scores == %{}
    end

    test "the three archetypes keep every field" do
      for c <- [Archetypes.fighter(), Archetypes.wizard(), Archetypes.rogue()] do
        w = add(World.new(), World.add_character(c))
        again = Codec.decode(Codec.encode(w)).characters[c.name]

        assert %Character{} = again
        assert again.name == c.name
        assert again.side == c.side
        assert again.class == c.class
        assert again.str == c.str and again.dex == c.dex and again.cha == c.cha
        assert again.ac == c.ac and again.hp == c.hp and again.max_hp == c.max_hp
        assert again.death_saves == c.death_saves
        assert again.saving_proficiencies == c.saving_proficiencies

        assert length(again.weapons) == length(c.weapons)
        assert Enum.map(again.weapons, & &1.name) == Enum.map(c.weapons, & &1.name)
        assert hd(again.weapons).finesse == hd(c.weapons).finesse
        assert hd(again.weapons).attack_ability == hd(c.weapons).attack_ability

        assert Enum.map(again.spells, & &1.name) == Enum.map(c.spells, & &1.name)

        if c.spells != [] do
          assert hd(again.spells).kind == hd(c.spells).kind
          assert hd(again.spells).casting_ability == hd(c.spells).casting_ability
        end
      end
    end

    test "a monster (goblin) keeps its AC and weapon ability" do
      w = add(World.new(), World.add_character(Monsters.goblin()))
      g = Codec.decode(Codec.encode(w)).characters["goblin"]
      assert g.ac == 15
      assert hd(g.weapons).attack_ability == :str
      assert hd(g.weapons).finesse == true
    end

    test "combat phase, initiative and the log tuples survive" do
      w =
        World.new()
        |> add(World.add_character(Archetypes.fighter()))
        |> add(World.add_character(Monsters.goblin()))
        |> add(World.begin_combat(["Thane", "goblin"]))
        |> add(World.narrate("dm", "the goblin snarls"))

      decoded = Codec.decode(Codec.encode(w))
      assert decoded.phase == :combat
      assert decoded.initiative_order == ["Thane", "goblin"]
      assert {"dm", "the goblin snarls"} in decoded.log
      assert {"dm", "combat begins: Thane → goblin"} in decoded.log
    end

    test "current_combatant survives" do
      w =
        World.new(
          phase: :combat,
          initiative_order: ["goblin", "Thane"],
          current_combatant: "goblin"
        )

      assert Codec.decode(Codec.encode(w)).current_combatant == "goblin"
    end

    test "current_combatant absent in old jsonb is nil" do
      w = World.new(phase: :combat, initiative_order: ["goblin", "Thane"])
      encoded = w |> Codec.encode() |> Map.delete("current_combatant")
      refute Map.has_key?(encoded, "current_combatant")

      {:ok, json} = Jason.encode(encoded)
      {:ok, decoded_map} = Jason.decode(json)

      decoded = Codec.decode(decoded_map)
      assert %World{} = decoded
      assert decoded.current_combatant == nil
    end

    test "concentrating survives" do
      c =
        Character.new(
          name: "hero",
          class: "cleric",
          hp: 10,
          max_hp: 10,
          side: "pc",
          concentrating: "bless"
        )

      w = add(World.new(), World.add_character(c))
      assert Codec.decode(Codec.encode(w)).characters["hero"].concentrating == "bless"
    end

    test "damage resistances/vulnerabilities/immunities survive" do
      c =
        Character.new(
          name: "hero",
          class: "fighter",
          hp: 10,
          max_hp: 10,
          side: "pc",
          damage_resistances: ["fire"],
          damage_vulnerabilities: ["bludgeoning"],
          damage_immunities: ["poison"]
        )

      w = add(World.new(), World.add_character(c))
      again = Codec.decode(Codec.encode(w)).characters["hero"]
      assert again.damage_resistances == ["fire"]
      assert again.damage_vulnerabilities == ["bludgeoning"]
      assert again.damage_immunities == ["poison"]
    end

    test "damage lists absent in old jsonb are []" do
      c = Character.new(name: "hero", class: "fighter", hp: 10, max_hp: 10, side: "pc")

      encoded =
        c
        |> Codec.encode_character()
        |> Map.drop([
          "damage_resistances",
          "damage_vulnerabilities",
          "damage_immunities"
        ])

      refute Map.has_key?(encoded, "damage_resistances")

      {:ok, json} = Jason.encode(encoded)
      {:ok, decoded_map} = Jason.decode(json)

      decoded = Codec.decode_character(decoded_map)
      assert decoded.damage_resistances == []
      assert decoded.damage_vulnerabilities == []
      assert decoded.damage_immunities == []
    end

    test "concentrating absent in old jsonb is nil" do
      c = Character.new(name: "hero", class: "fighter", hp: 10, max_hp: 10, side: "pc")
      encoded = c |> Codec.encode_character() |> Map.delete("concentrating")
      refute Map.has_key?(encoded, "concentrating")

      {:ok, json} = Jason.encode(encoded)
      {:ok, decoded_map} = Jason.decode(json)

      decoded = Codec.decode_character(decoded_map)
      assert decoded.concentrating == nil
    end

    test "raging survives" do
      c =
        Character.new(
          name: "hero",
          class: "barbarian",
          hp: 14,
          max_hp: 14,
          side: "pc",
          raging: true
        )

      w = add(World.new(), World.add_character(c))
      assert Codec.decode(Codec.encode(w)).characters["hero"].raging == true
    end

    test "raging absent in old jsonb is false" do
      c = Character.new(name: "hero", class: "fighter", hp: 10, max_hp: 10, side: "pc")
      encoded = c |> Codec.encode_character() |> Map.delete("raging")
      refute Map.has_key?(encoded, "raging")

      {:ok, json} = Jason.encode(encoded)
      {:ok, decoded_map} = Jason.decode(json)

      decoded = Codec.decode_character(decoded_map)
      assert decoded.raging == false
    end

    test "reckless survives" do
      c =
        Character.new(
          name: "hero",
          class: "barbarian",
          hp: 14,
          max_hp: 14,
          side: "pc",
          reckless: true
        )

      w = add(World.new(), World.add_character(c))
      assert Codec.decode(Codec.encode(w)).characters["hero"].reckless == true
    end

    test "reckless absent in old jsonb is false" do
      c = Character.new(name: "hero", class: "fighter", hp: 10, max_hp: 10, side: "pc")
      encoded = c |> Codec.encode_character() |> Map.delete("reckless")
      refute Map.has_key?(encoded, "reckless")

      {:ok, json} = Jason.encode(encoded)
      {:ok, decoded_map} = Jason.decode(json)

      decoded = Codec.decode_character(decoded_map)
      assert decoded.reckless == false
    end

    test "second_wind_used survives" do
      c =
        Character.new(
          name: "hero",
          class: "fighter",
          hp: 12,
          max_hp: 12,
          side: "pc",
          second_wind_used: true
        )

      w = add(World.new(), World.add_character(c))
      assert Codec.decode(Codec.encode(w)).characters["hero"].second_wind_used == true
    end

    test "second_wind_used absent in old jsonb is false" do
      c = Character.new(name: "hero", class: "fighter", hp: 10, max_hp: 10, side: "pc")
      encoded = c |> Codec.encode_character() |> Map.delete("second_wind_used")
      refute Map.has_key?(encoded, "second_wind_used")

      {:ok, json} = Jason.encode(encoded)
      {:ok, decoded_map} = Jason.decode(json)

      decoded = Codec.decode_character(decoded_map)
      assert decoded.second_wind_used == false
    end

    test "action_surge_used survives" do
      c =
        Character.new(
          name: "hero",
          class: "fighter",
          hp: 12,
          max_hp: 12,
          side: "pc",
          action_surge_used: true
        )

      w = add(World.new(), World.add_character(c))
      assert Codec.decode(Codec.encode(w)).characters["hero"].action_surge_used == true
    end

    test "action_surge_used absent in old jsonb is false" do
      c = Character.new(name: "hero", class: "fighter", hp: 10, max_hp: 10, side: "pc")
      encoded = c |> Codec.encode_character() |> Map.delete("action_surge_used")
      refute Map.has_key?(encoded, "action_surge_used")

      {:ok, json} = Jason.encode(encoded)
      {:ok, decoded_map} = Jason.decode(json)

      decoded = Codec.decode_character(decoded_map)
      assert decoded.action_surge_used == false
    end

    test "fighting_style survives" do
      c =
        Character.new(
          name: "hero",
          class: "fighter",
          hp: 12,
          max_hp: 12,
          side: "pc",
          fighting_style: "archery"
        )

      w = add(World.new(), World.add_character(c))
      assert Codec.decode(Codec.encode(w)).characters["hero"].fighting_style == "archery"
    end

    test "fighting_style absent in old jsonb is nil" do
      c = Character.new(name: "hero", class: "fighter", hp: 10, max_hp: 10, side: "pc")
      encoded = c |> Codec.encode_character() |> Map.delete("fighting_style")
      refute Map.has_key?(encoded, "fighting_style")

      {:ok, json} = Jason.encode(encoded)
      {:ok, decoded_map} = Jason.decode(json)

      decoded = Codec.decode_character(decoded_map)
      assert decoded.fighting_style == nil
    end

    test "smite_slot survives" do
      c =
        Character.new(
          name: "hero",
          class: "paladin",
          hp: 18,
          max_hp: 18,
          side: "pc",
          smite_slot: 2
        )

      w = add(World.new(), World.add_character(c))
      assert Codec.decode(Codec.encode(w)).characters["hero"].smite_slot == 2
    end

    test "smite_slot absent in old jsonb is nil" do
      c = Character.new(name: "hero", class: "paladin", hp: 18, max_hp: 18, side: "pc")
      encoded = c |> Codec.encode_character() |> Map.delete("smite_slot")
      refute Map.has_key?(encoded, "smite_slot")

      {:ok, json} = Jason.encode(encoded)
      {:ok, decoded_map} = Jason.decode(json)

      decoded = Codec.decode_character(decoded_map)
      assert decoded.smite_slot == nil
    end

    test "lay_on_hands_pool survives" do
      c =
        Character.new(
          name: "hero",
          class: "paladin",
          hp: 18,
          max_hp: 18,
          side: "pc",
          lay_on_hands_pool: 9
        )

      w = add(World.new(), World.add_character(c))
      assert Codec.decode(Codec.encode(w)).characters["hero"].lay_on_hands_pool == 9
    end

    test "lay_on_hands_pool absent in old jsonb is 0" do
      c = Character.new(name: "hero", class: "paladin", hp: 18, max_hp: 18, side: "pc")
      encoded = c |> Codec.encode_character() |> Map.delete("lay_on_hands_pool")
      refute Map.has_key?(encoded, "lay_on_hands_pool")

      {:ok, json} = Jason.encode(encoded)
      {:ok, decoded_map} = Jason.decode(json)

      decoded = Codec.decode_character(decoded_map)
      assert decoded.lay_on_hands_pool == 0
    end

    test "divine_sense_uses survives" do
      c =
        Character.new(
          name: "hero",
          class: "paladin",
          hp: 18,
          max_hp: 18,
          side: "pc",
          divine_sense_uses: 3
        )

      w = add(World.new(), World.add_character(c))
      assert Codec.decode(Codec.encode(w)).characters["hero"].divine_sense_uses == 3
    end

    test "divine_sense_uses absent in old jsonb is 0" do
      c = Character.new(name: "hero", class: "paladin", hp: 18, max_hp: 18, side: "pc")
      encoded = c |> Codec.encode_character() |> Map.delete("divine_sense_uses")
      refute Map.has_key?(encoded, "divine_sense_uses")

      {:ok, json} = Jason.encode(encoded)
      {:ok, decoded_map} = Jason.decode(json)

      decoded = Codec.decode_character(decoded_map)
      assert decoded.divine_sense_uses == 0
    end

    test "channel_divinity_used survives" do
      c =
        Character.new(
          name: "hero",
          class: "cleric",
          hp: 16,
          max_hp: 16,
          side: "pc",
          channel_divinity_used: true
        )

      w = add(World.new(), World.add_character(c))
      assert Codec.decode(Codec.encode(w)).characters["hero"].channel_divinity_used == true
    end

    test "channel_divinity_used absent in old jsonb is false" do
      c = Character.new(name: "hero", class: "cleric", hp: 16, max_hp: 16, side: "pc")
      encoded = c |> Codec.encode_character() |> Map.delete("channel_divinity_used")
      refute Map.has_key?(encoded, "channel_divinity_used")

      {:ok, json} = Jason.encode(encoded)
      {:ok, decoded_map} = Jason.decode(json)

      decoded = Codec.decode_character(decoded_map)
      assert decoded.channel_divinity_used == false
    end

    test "death_saves tracker survives" do
      c =
        Character.new(
          name: "hero",
          class: "fighter",
          hp: 0,
          max_hp: 12,
          side: "pc",
          death_saves: %{successes: 1, fails: 2}
        )

      w = add(World.new(), World.add_character(c))

      assert Codec.decode(Codec.encode(w)).characters["hero"].death_saves ==
               %{successes: 1, fails: 2}
    end
  end

  describe "the stored form is JSON-safe" do
    test "encode yields a plain map Jason can round-trip, then decode back to structs" do
      w =
        World.new()
        |> add(World.add_character(Archetypes.wizard()))
        |> add(World.begin_combat(["Lyra"]))

      encoded = Codec.encode(w)
      refute Map.has_key?(encoded, :__struct__)

      {:ok, json} = Jason.encode(encoded)
      {:ok, decoded_map} = Jason.decode(json)
      assert %World{phase: :combat} = Codec.decode(decoded_map)
      assert %Character{} = Codec.decode(decoded_map).characters["Lyra"]
    end

    test "spell_slots survives a Jason round-trip with integer level keys (regression)" do
      # Bug: JSON/jsonb stringifies the inner level keys, so a world rehydrated
      # from Postgres reported zero slots and blocked casting (World.has_slot?
      # looks up by integer). This pins the fix in Codec.decode.
      w =
        World.new()
        |> add(World.add_character(Archetypes.wizard()))
        |> World.init_spell_slots()

      caster = Archetypes.wizard().name
      # Sanity: the fresh world has a level-1 slot before serialization.
      assert World.has_slot?(w, caster, 1)

      {:ok, json} = Jason.encode(Codec.encode(w))
      {:ok, decoded_map} = Jason.decode(json)

      decoded = Codec.decode(decoded_map)

      # After a full JSON round-trip the caster can still cast a level-1 spell.
      assert World.has_slot?(decoded, caster, 1)
      # And the inner level key is an integer, not "1".
      assert is_integer(hd(Map.keys(decoded.spell_slots[caster])))
    end

    test "decode(nil) returns a pristine world instead of crashing (regression)" do
      assert %World{} = Codec.decode(nil)
      assert Codec.decode(nil) == World.new()
    end
  end

  defp add(world, change) do
    {:ok, w} = change.(world)
    w
  end
end
