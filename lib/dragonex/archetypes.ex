defmodule Dragonex.Archetypes do
  @moduledoc """
  Three prebuilt, fully-configured characters covering the classic tabletop triangle:

    * `fighter/1` — STR melee, high HP/AC, simple attack rolls.
    * `wizard/1`  — INT caster, spell save DC + spell attack, low HP.
    * `rogue/1`   — DEX attacker, finesse weapons + ranged.

  They exist to exercise the Rules layer end-to-end without a character editor.
  Every value (abilities, HP, AC, gear) is canonical 5e level-1.

  Options: `name:` and `backstory:` to personalize; everything else is fixed.
  """

  alias Dragonex.{Character, Item, Spell}
  alias Dragonex.Heroes.{Equipment, Spells}

  @type opts :: [{:name, String.t()} | {:backstory, String.t()}]

  @spec fighter(opts()) :: Character.t()
  def fighter(opts \\ []) do
    %Character{
      name: Keyword.get(opts, :name, "Thane"),
      race: "human",
      class: "fighter",
      level: 1,
      str: 16,
      dex: 12,
      con: 14,
      int: 10,
      wis: 10,
      cha: 10,
      hp: 12,
      max_hp: 12,
      temp_hp: 0,
      concentrating: nil,
      raging: false,
      reckless: false,
      second_wind_used: false,
      action_surge_used: false,
      fighting_style: "dueling",
      smite_slot: nil,
      lay_on_hands_pool: 0,
      bardic_inspiration_uses: 0,
      inspired: false,
      arcane_recovery_used: false,
      divine_sense_uses: 0,
      channel_divinity_used: false,
      ki: 0,
      sorcery_points: 0,
      damage_resistances: [],
      damage_vulnerabilities: [],
      damage_immunities: [],
      ac: 18,
      speed: 30,
      backstory:
        Keyword.get(
          opts,
          :backstory,
          "A retired soldier who took up the sword again after his village burned."
        ),
      weapons: [Equipment.weapon("longsword"), Equipment.weapon("javelin")],
      spells: [],
      inventory: [
        %Item{name: "chain mail", qty: 1, kind: :armor},
        %Item{name: "shield", qty: 1, kind: :armor},
        %Item{name: "explorer's pack", qty: 1, kind: :gear},
        %Item{name: "torch", qty: 4, kind: :gear}
      ],
      conditions: [],
      death_saves: %{successes: 0, fails: 0},
      skill_proficiencies: ~w(athletics perception),
      saving_proficiencies: ["str", "con"]
    }
  end

  @spec wizard(opts()) :: Character.t()
  def wizard(opts \\ []) do
    %Character{
      name: Keyword.get(opts, :name, "Lyra"),
      race: "elf",
      class: "wizard",
      level: 1,
      str: 8,
      dex: 14,
      con: 13,
      int: 16,
      wis: 12,
      cha: 10,
      hp: 7,
      max_hp: 7,
      temp_hp: 0,
      concentrating: nil,
      raging: false,
      reckless: false,
      second_wind_used: false,
      action_surge_used: false,
      fighting_style: nil,
      smite_slot: nil,
      lay_on_hands_pool: 0,
      bardic_inspiration_uses: 0,
      inspired: false,
      arcane_recovery_used: false,
      divine_sense_uses: 0,
      channel_divinity_used: false,
      ki: 0,
      sorcery_points: 0,
      damage_resistances: [],
      damage_vulnerabilities: [],
      damage_immunities: [],
      ac: 12,
      speed: 30,
      backstory:
        Keyword.get(
          opts,
          :backstory,
          "An apprentice who fled her tower with a half-finished spellbook."
        ),
      weapons: [Equipment.weapon("quarterstaff")],
      spells: [
        firebolt(),
        wizard_cantrip("ray of frost"),
        wizard_cantrip("mage hand"),
        magic_missile(),
        shield()
      ],
      inventory: [
        %Item{name: "spellbook", qty: 1, kind: :gear},
        %Item{name: "component pouch", qty: 1, kind: :gear}
      ],
      conditions: [],
      death_saves: %{successes: 0, fails: 0},
      skill_proficiencies: ~w(arcana investigation perception),
      racial_traits: ~w(darkvision fey_ancestry trance),
      saving_proficiencies: ["int", "wis"]
    }
  end

  @spec rogue(opts()) :: Character.t()
  def rogue(opts \\ []) do
    %Character{
      name: Keyword.get(opts, :name, "Vex"),
      race: "halfling",
      class: "rogue",
      level: 1,
      str: 10,
      dex: 16,
      con: 14,
      int: 12,
      wis: 12,
      cha: 10,
      hp: 10,
      max_hp: 10,
      temp_hp: 0,
      concentrating: nil,
      raging: false,
      reckless: false,
      second_wind_used: false,
      action_surge_used: false,
      fighting_style: nil,
      smite_slot: nil,
      lay_on_hands_pool: 0,
      bardic_inspiration_uses: 0,
      inspired: false,
      arcane_recovery_used: false,
      divine_sense_uses: 0,
      channel_divinity_used: false,
      ki: 0,
      sorcery_points: 0,
      damage_resistances: [],
      damage_vulnerabilities: [],
      damage_immunities: [],
      ac: 14,
      speed: 25,
      backstory:
        Keyword.get(
          opts,
          :backstory,
          "A street thief who stumbled into something far bigger than a purse."
        ),
      weapons: [Equipment.weapon("shortsword"), Equipment.weapon("shortbow")],
      spells: [],
      inventory: [
        %Item{name: "leather armor", qty: 1, kind: :armor},
        %Item{name: "thieves' tools", qty: 1, kind: :gear},
        %Item{name: "dagger", qty: 2, kind: :weapon},
        # The shortbow needs them: without arrows the narration refused shots.
        %Item{name: "arrows", qty: 20, kind: :gear}
      ],
      conditions: [],
      death_saves: %{successes: 0, fails: 0},
      skill_proficiencies: ~w(stealth perception investigation acrobatics),
      expertise: ~w(stealth perception),
      racial_traits: ~w(lucky brave halfling_nimbleness),
      saving_proficiencies: ["dex", "int"]
    }
  end

  defp wizard_cantrip(name), do: name |> Spells.get() |> Spells.to_character_spell(:int)

  defp firebolt,
    do: %Spell{
      name: "firebolt",
      level: 0,
      kind: :attack,
      casting_ability: :int,
      dice: "1d10",
      damage_type: "fire",
      effect: "A streak of flame streaks to a creature or object."
    }

  defp magic_missile,
    do: %Spell{
      name: "magic missile",
      level: 1,
      kind: :automatic,
      casting_ability: :int,
      dice: "3d4+3",
      damage_type: "force",
      effect: "Three darts of force; each deals 1d4+1 and always hits."
    }

  defp shield,
    do: %Spell{
      name: "shield",
      level: 1,
      kind: :automatic,
      casting_ability: :int,
      effect: "Reaction; +5 AC until the start of your next turn."
    }
end
