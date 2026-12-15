defmodule Dragonex.MultiLevelTest do
  @moduledoc """
  Multi-level HP computation (builder) and the level_up World change.
  """

  use ExUnit.Case, async: true

  alias Dragonex.{Character, Heroes, World}

  describe "builder HP progression" do
    test "level 1 fighter (d10, con 15 → +2): HP 12" do
      {:ok, c} =
        Heroes.build(%{
          name: "Hero",
          race: "human",
          class: "fighter",
          background: "bellwatch veteran",
          level: 1
        })

      # human con 14+1=15 → +2; d10 max = 10
      assert c.hp == 12
      assert c.max_hp == 12
    end

    test "level 3 fighter: HP 12 + 2*(6+2) = 28" do
      {:ok, c} =
        Heroes.build(%{
          name: "Hero",
          race: "human",
          class: "fighter",
          background: "bellwatch veteran",
          level: 3
        })

      # Level 1: 10 + 2 = 12
      # Level 2: +6 + 2 = 8
      # Level 3: +6 + 2 = 8
      assert c.hp == 28
      assert c.max_hp == 28
    end

    test "level 5 wizard: HP scales with d6 + con" do
      {:ok, c} =
        Heroes.build(%{
          name: "Mage",
          race: "human",
          class: "wizard",
          background: "ash archivist",
          level: 5
        })

      # con 14+1=15 → +2; d6
      # Level 1: 6 + 2 = 8
      # Level 2-5: 4 × (4 + 2) = 24
      assert c.hp == 32
      assert c.level == 5
    end

    test "proficiency bonus increases with level" do
      {:ok, c3} =
        Heroes.build(%{
          name: "H",
          race: "human",
          class: "fighter",
          background: "bellwatch veteran",
          level: 3
        })

      # Level 3 → proficiency 2
      assert Dragonex.Rules.Ability.proficiency(c3.level) == 2

      {:ok, c5} =
        Heroes.build(%{
          name: "H",
          race: "human",
          class: "fighter",
          background: "bellwatch veteran",
          level: 5
        })

      # Level 5 → proficiency 3
      assert Dragonex.Rules.Ability.proficiency(c5.level) == 3
    end

    test "hill dwarf hp_bonus applies every level" do
      {:ok, c1} =
        Heroes.build(%{
          name: "Dorin",
          race: "dwarf",
          subrace: "hill",
          class: "fighter",
          background: "bellwatch veteran",
          level: 1
        })

      # Level 1: d10(10) + con_mod(16→3) + hill(1) = 14
      assert c1.hp == 14

      {:ok, c3} =
        Heroes.build(%{
          name: "Dorin",
          race: "dwarf",
          subrace: "hill",
          class: "fighter",
          background: "bellwatch veteran",
          level: 3
        })

      # Level 1: 14
      # Level 2: +6 + 3 + 1 = 10
      # Level 3: +6 + 3 + 1 = 10
      assert c3.hp == 34
    end
  end

  describe "World.level_up/1" do
    test "increments level and adds avg HP" do
      fighter =
        Character.new(
          name: "hero",
          class: "fighter",
          level: 1,
          hp: 12,
          max_hp: 12,
          ac: 16,
          str: 16,
          dex: 12,
          con: 14,
          int: 10,
          wis: 10,
          cha: 10,
          side: "pc"
        )

      {:ok, w} = World.add_character(fighter).(World.new())
      {:ok, w2} = World.level_up("hero").(w)

      hero = w2.characters["hero"]
      assert hero.level == 2
      # Fighter d10: avg = 6, con_mod(14) = +2 → +8 HP al máximo
      assert hero.max_hp == 20
      # RAW 5e: subir de nivel NO cura. El hp actual se conserva (12 → 12).
      assert hero.hp == 12
    end

    test "grows caster capacity while preserving expended slots" do
      wizard =
        Character.new(
          name: "Lyra",
          class: "wizard",
          level: 1,
          hp: 8,
          max_hp: 8,
          ac: 10,
          str: 8,
          dex: 14,
          con: 14,
          int: 16,
          wis: 12,
          cha: 10,
          side: "pc"
        )

      {:ok, w} = World.add_character(wizard).(World.new())
      w = World.init_spell_slots(w)

      # Exhaust both level-1 slots
      {:ok, w} = World.consume_slot("Lyra", 1).(w)
      {:ok, w} = World.consume_slot("Lyra", 1).(w)
      assert w.spell_slots["Lyra"][1] == 0

      # Level 2 has capacity 3×1; the two expended slots stay spent.
      {:ok, w2} = World.level_up("Lyra").(w)
      assert w2.spell_slots["Lyra"][1] == 1
    end

    test "refuses level 20" do
      hero =
        Character.new(name: "max", class: "fighter", level: 20, hp: 100, max_hp: 100, side: "pc")

      {:ok, w} = World.add_character(hero).(World.new())

      assert {:error, msg} = World.level_up("max").(w)
      assert msg =~ "nivel máximo"
    end
  end

  describe "World.level_up/2 con choices" do
    test "aplica ASI a nivel 4 conservando el estado transitorio" do
      hero =
        Character.new(
          name: "h",
          class: "fighter",
          level: 3,
          hp: 5,
          max_hp: 26,
          ac: 16,
          str: 16,
          dex: 12,
          con: 14,
          int: 10,
          wis: 10,
          cha: 10,
          side: "pc",
          conditions: [%{condition: "prone"}]
        )

      {:ok, w} = World.add_character(hero).(World.new())
      {:ok, w2} = World.level_up("h", %{asi: %{str: 2}}).(w)
      h2 = w2.characters["h"]

      assert h2.level == 4
      assert h2.str == 18
      # RAW 5e: subir de nivel NO cura. Sin ASI de CON, el hp actual se conserva
      # exactamente (5 → 5); solo sube el máximo. El daño sufrido persiste.
      assert h2.hp == 5
      assert h2.max_hp > hero.max_hp
      # Estado transitorio conservado
      assert h2.conditions == [%{condition: "prone"}]
    end

    test "añade hechizos elegidos y refresca slots" do
      wizard =
        Character.new(
          name: "w",
          class: "wizard",
          level: 1,
          hp: 8,
          max_hp: 8,
          str: 8,
          dex: 14,
          con: 14,
          int: 16,
          wis: 12,
          cha: 10,
          side: "pc"
        )

      {:ok, w} = World.add_character(wizard).(World.new())
      {:ok, w2} = World.level_up("w", %{spells_added: ["shield"]}).(w)

      assert Enum.any?(w2.characters["w"].spells, &(&1.name == "shield"))
    end
  end
end
