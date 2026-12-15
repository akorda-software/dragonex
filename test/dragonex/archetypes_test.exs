defmodule Dragonex.ArchetypesTest do
  use ExUnit.Case, async: true

  alias Dragonex.{Actions, Archetypes, Character, I18n, Rules.Combat, Spell, Weapon, World}

  describe "fighter/1" do
    test "has the canonical level-1 melee stats" do
      f = Archetypes.fighter()
      assert f.class == "fighter"
      assert f.level == 1
      assert f.str == 16
      assert f.hp == 12 and f.max_hp == 12
      assert f.ac == 18
      assert f.fighting_style == "dueling"
      assert f.skill_proficiencies == ~w(athletics perception)
      assert for(i <- f.inventory, i.kind == :armor, do: i.name) == ["chain mail", "shield"]
      assert [%Weapon{name: "longsword"}, %Weapon{name: "javelin"}] = f.weapons
    end

    test "accepts a custom name and backstory" do
      f = Archetypes.fighter(name: "Bryn", backstory: "ex-mercenary")
      assert f.name == "Bryn"
      assert f.backstory == "ex-mercenary"
    end
  end

  describe "wizard/1" do
    test "casts and exposes a working spell save DC" do
      w = Archetypes.wizard()
      assert w.class == "wizard"
      assert w.skill_proficiencies == ~w(arcana investigation perception)
      assert "darkvision" in w.racial_traits

      assert for(s <- w.spells, s.level == 0, do: s.name) == [
               "firebolt",
               "ray of frost",
               "mage hand"
             ]

      firebolt = Enum.find(w.spells, &(&1.name == "firebolt"))
      assert %Spell{} = firebolt
      assert Combat.spell_save_dc(w, firebolt) == 13
    end
  end

  test "Lyra casts her new cantrips without spending slots in both table languages" do
    wizard = Archetypes.wizard()
    world = World.new(characters: %{"Lyra" => wizard}) |> World.init_spell_slots()

    for locale <- [:es, :en] do
      I18n.put_locale(locale)

      assert {:ok, _, ray} =
               Actions.spell(world, "Lyra", "ray of frost", "Lyra", fn
                 20 -> 15
                 8 -> 3
               end)

      assert {:ok, hit} = ray.(world)
      assert hit.characters["Lyra"].hp == 4
      assert hit.spell_slots == world.spell_slots

      assert {:ok, msg, hand} =
               Actions.spell(world, "Lyra", "mage hand", "Lyra", fn _ ->
                 flunk("unexpected roll")
               end)

      data = Dragonex.Heroes.Spells.get("mage hand")
      assert msg =~ if(locale == :en, do: data.effect_en, else: data.effect)
      assert {:ok, ^world} = hand.(world)
    end
  end

  describe "rogue/1" do
    test "wields a finesse weapon" do
      r = Archetypes.rogue()
      shortsword = Enum.find(r.weapons, &(&1.name == "shortsword"))
      assert shortsword.finesse
      assert r.skill_proficiencies == ~w(stealth perception investigation acrobatics)
      assert r.expertise == ~w(stealth perception)
      assert r.racial_traits == ~w(lucky brave halfling_nimbleness)
      assert r.speed == 25
    end
  end

  describe "every archetype" do
    test "passes the character changeset (bounds stay OutputSchema-valid)" do
      for c <- [Archetypes.fighter(), Archetypes.wizard(), Archetypes.rogue()] do
        attrs =
          c
          |> Map.from_struct()
          |> Enum.reject(fn {k, _} -> k == :__meta__ end)
          |> Map.new()

        changeset = Character.changeset(%Character{}, attrs)
        assert changeset.valid?, explain(changeset)
      end
    end

    test "death-save tracker starts clean" do
      for c <- [Archetypes.fighter(), Archetypes.wizard(), Archetypes.rogue()] do
        assert c.death_saves == %{successes: 0, fails: 0}
      end
    end
  end

  defp explain(changeset) do
    Enum.map_join(changeset.errors, ", ", fn {field, {msg, _}} -> "#{field}: #{msg}" end)
  end
end
