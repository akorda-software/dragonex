defmodule Dragonex.ActionChoiceTest do
  use ExUnit.Case, async: true

  alias Dragonex.{ActionChoice, Archetypes, I18n, Item, Monsters, Spell, Weapon, World}

  setup do
    I18n.put_locale(:es)
    :ok
  end

  defp world_with(characters, opts \\ []) do
    phase = Keyword.get(opts, :phase, :combat)
    spell_slots = Keyword.get(opts, :spell_slots, %{})

    world =
      Enum.reduce(characters, World.new(), fn c, w ->
        {:ok, w} = World.add_character(c).(w)
        w
      end)

    world =
      if phase == :combat do
        order = Enum.map(characters, & &1.name)
        {:ok, w} = World.begin_combat(order).(world)
        w
      else
        world
      end

    %{world | spell_slots: Map.merge(world.spell_slots, spell_slots)}
  end

  defp multi_weapon_fighter do
    longsword = %Weapon{
      name: "longsword",
      dice: "1d8",
      damage_type: "slashing",
      attack_ability: :str,
      finesse: false,
      ranged: false
    }

    shortbow = %Weapon{
      name: "shortbow",
      dice: "1d6",
      damage_type: "piercing",
      attack_ability: :dex,
      finesse: false,
      ranged: true
    }

    dagger = %Weapon{
      name: "dagger",
      dice: "1d4",
      damage_type: "piercing",
      attack_ability: :str,
      finesse: true,
      ranged: false
    }

    %{
      Archetypes.fighter()
      | weapons: [longsword, shortbow, dagger],
        inventory: [%Item{name: "arrows", kind: :gear, qty: 12}]
    }
  end

  defp multi_spell_caster(opts \\ []) do
    fire_bolt = %Spell{
      name: "fire bolt",
      level: 0,
      kind: :attack,
      casting_ability: :int,
      dice: "1d10",
      damage_type: "fire"
    }

    magic_missile = %Spell{
      name: "magic missile",
      level: 1,
      kind: :automatic,
      casting_ability: :int,
      dice: "3d4+3",
      damage_type: "force"
    }

    cure_wounds = %Spell{
      name: "cure wounds",
      level: 1,
      kind: :automatic,
      casting_ability: :wis,
      dice: "1d8",
      damage_type: nil
    }

    shield = %Spell{
      name: "shield",
      level: 1,
      kind: :automatic,
      casting_ability: :int
    }

    bless = %Spell{
      name: "bless",
      level: 1,
      kind: :automatic,
      casting_ability: :wis
    }

    base = %{
      Archetypes.wizard()
      | name: "Lyra",
        level: Keyword.get(opts, :level, 3),
        concentrating: Keyword.get(opts, :concentrating),
        raging: Keyword.get(opts, :raging, false),
        wild_shape: Keyword.get(opts, :wild_shape),
        spells: Keyword.get(opts, :spells, [fire_bolt, magic_missile, cure_wounds, shield, bless])
    }

    base
  end

  defp goblin(name, hp \\ 7) do
    %{Monsters.goblin() | name: name, hp: hp, max_hp: 7}
  end

  describe "weapons" do
    test "generic attack with multiple weapons and multiple enemies asks for both" do
      world = world_with([multi_weapon_fighter(), goblin("Goblin 1"), goblin("Goblin 2")])

      assert {:choose, choice} = ActionChoice.analyze("Ataco con todo", world, "Thane")
      assert choice.kind == :weapon
      assert choice.needs_item?
      assert length(choice.item_options) == 3
      assert Enum.map(choice.item_options, & &1.key) == ["longsword", "shortbow", "dagger"]
      assert Enum.map(ActionChoice.current_targets(choice), & &1.name) == ["Goblin 1", "Goblin 2"]
      refute ActionChoice.ready?(choice)

      choice = ActionChoice.select_item(choice, "weapon:longsword")
      refute ActionChoice.ready?(choice)

      choice = ActionChoice.select_target(choice, "Goblin 2")
      assert ActionChoice.ready?(choice)
      assert ActionChoice.compose(choice) == "Ataco con todo (con Espada larga contra Goblin 2)"
    end

    test "generic attack when a unique enemy is already named asks only for the weapon" do
      world = world_with([multi_weapon_fighter(), goblin("Goblin 1"), goblin("Goblin 2")])

      assert {:choose, choice} =
               ActionChoice.analyze("Ataco con todo al Goblin 1", world, "Thane")

      assert choice.kind == :weapon
      assert choice.needs_item?
      assert ActionChoice.current_targets(choice) == []

      choice = ActionChoice.select_item(choice, "weapon:dagger")
      assert ActionChoice.ready?(choice)
      assert ActionChoice.compose(choice) == "Ataco con todo al Goblin 1 (con Daga)"
    end

    test "ambiguous target word narrows target options to matching enemies" do
      orc = %{Monsters.orc() | name: "Orco jefe", hp: 15, max_hp: 15}
      world = world_with([multi_weapon_fighter(), goblin("Goblin 1"), goblin("Goblin 2"), orc])

      assert {:choose, choice} =
               ActionChoice.analyze("Ataco con mi espada larga al goblin", world, "Thane")

      assert choice.kind == :target
      refute choice.needs_item?
      assert choice.fixed_item_label == "Espada larga"
      assert Enum.map(ActionChoice.current_targets(choice), & &1.name) == ["Goblin 1", "Goblin 2"]

      choice = ActionChoice.select_target(choice, "Goblin 1")
      assert ActionChoice.ready?(choice)

      assert ActionChoice.compose(choice) ==
               "Ataco con mi espada larga al goblin (contra Goblin 1)"
    end

    test "unique weapon root skips weapon picker; ambiguous weapon root narrows options" do
      world = world_with([multi_weapon_fighter(), goblin("Goblin")])

      assert :direct == ActionChoice.analyze("Ataco con la espada al goblin", world, "Thane")

      two_swords = %{
        multi_weapon_fighter()
        | weapons: [
            %Weapon{
              name: "longsword",
              dice: "1d8",
              damage_type: "slashing",
              attack_ability: :str
            },
            %Weapon{
              name: "shortsword",
              dice: "1d6",
              damage_type: "piercing",
              attack_ability: :str,
              finesse: true
            },
            %Weapon{
              name: "shortbow",
              dice: "1d6",
              damage_type: "piercing",
              attack_ability: :dex,
              ranged: true
            }
          ]
      }

      world2 = world_with([two_swords, goblin("Goblin")])

      assert {:choose, choice} =
               ActionChoice.analyze("Ataco con la espada al goblin", world2, "Thane")

      assert Enum.map(choice.item_options, & &1.key) == ["longsword", "shortsword"]
    end

    test "ranged verb resolves uniquely when only one ranged weapon is carried" do
      world = world_with([multi_weapon_fighter(), goblin("Goblin")])

      assert :direct == ActionChoice.analyze("Disparo al goblin", world, "Thane")
      assert :direct == ActionChoice.analyze("Disparo una flecha al goblin", world, "Thane")
    end

    test "weapon without ammo is marked disabled and cannot be selected" do
      no_arrows = %{multi_weapon_fighter() | inventory: []}
      world = world_with([no_arrows, goblin("Goblin")])

      assert {:choose, choice} = ActionChoice.analyze("Ataco con todo al goblin", world, "Thane")
      bow = Enum.find(choice.item_options, &(&1.key == "shortbow"))
      assert bow.disabled?
      assert bow.reason =~ "Sin"

      unchanged = ActionChoice.select_item(choice, "weapon:shortbow")
      assert unchanged.selected_item == nil
    end

    test "only one usable weapon left (bow out of ammo) proceeds directly against single foe" do
      fighter = %{
        multi_weapon_fighter()
        | weapons: Enum.take(multi_weapon_fighter().weapons, 2),
          inventory: []
      }

      world = world_with([fighter, goblin("Goblin")])
      assert :direct == ActionChoice.analyze("Ataco con todo al goblin", world, "Thane")
    end

    test "unarmed strikes, maneuvers, quotes, orders and questions bypass the selector" do
      world = world_with([multi_weapon_fighter(), goblin("Goblin 1"), goblin("Goblin 2")])

      assert :direct == ActionChoice.analyze("Le doy un puñetazo al goblin", world, "Thane")
      assert :direct == ActionChoice.analyze("Esquivo los ataques", world, "Thane")
      assert :direct == ActionChoice.analyze("Le digo a Lyra que ataque con todo", world, "Thane")
      assert :direct == ActionChoice.analyze("«Ataco con todo», bromea Thane", world, "Thane")
      assert :direct == ActionChoice.analyze("Antes de atacar, observo la puerta", world, "Thane")
      assert :direct == ActionChoice.analyze("Before I attack, I check the lock", world, "Thane")
      assert :direct == ActionChoice.analyze("¿Puedo atacar con todo al goblin?", world, "Thane")
      assert :direct == ActionChoice.analyze("¿Puedo atacar con todo", world, "Thane")

      assert :direct ==
               ActionChoice.analyze("Desenvaino mi espada larga y miro alrededor", world, "Thane")

      assert :direct == ActionChoice.analyze("Me detengo de golpe y escucho", world, "Thane")
      assert :direct == ActionChoice.analyze("Me pego a la pared para esconderme", world, "Thane")
      assert :direct == ActionChoice.analyze("Me cubro del ataque", world, "Thane")
      assert :direct == ActionChoice.analyze("Rezo una plegaria rápida", world, "Thane")
      assert :direct == ActionChoice.analyze("Uso Segundo aliento para curarme", world, "Thane")
    end

    test "non-casting spell words like escudo or luz do not swallow a weapon attack" do
      paladin = %{
        multi_weapon_fighter()
        | spells: [
            %Spell{name: "shield", level: 1, kind: :automatic, casting_ability: :cha},
            %Spell{name: "light", level: 0, kind: :automatic, casting_ability: :cha}
          ]
      }

      world =
        world_with([paladin, goblin("Goblin 1"), goblin("Goblin 2")],
          spell_slots: %{"Thane" => %{1 => 2}}
        )

      assert {:choose, choice} =
               ActionChoice.analyze("Levanto mi escudo y ataco con todo", world, "Thane")

      assert choice.kind == :weapon

      assert {:choose, choice2} =
               ActionChoice.analyze("Ataco bajo la luz de la antorcha", world, "Thane")

      assert choice2.kind == :weapon

      assert :direct == ActionChoice.analyze("Busco una luz en la oscuridad", world, "Thane")
    end

    test "spear noun vs verb lanza is disambiguated" do
      spearman = %{
        multi_weapon_fighter()
        | weapons: [
            %Weapon{name: "spear", dice: "1d6", damage_type: "piercing", attack_ability: :str},
            %Weapon{name: "longsword", dice: "1d8", damage_type: "slashing", attack_ability: :str}
          ]
      }

      world = world_with([spearman, goblin("Goblin")])

      assert :direct == ActionChoice.analyze("Ataco con mi lanza al goblin", world, "Thane")

      assert {:choose, choice} =
               ActionChoice.analyze("Se lanza y ataco con todo al goblin", world, "Thane")

      assert choice.kind == :weapon
      assert length(choice.item_options) == 2
    end

    test "downed or incapacitated character never opens the selector" do
      downed = %{multi_weapon_fighter() | hp: 0}
      world = world_with([downed, goblin("Goblin 1"), goblin("Goblin 2")])
      assert :direct == ActionChoice.analyze("Ataco con todo", world, "Thane")

      paralyzed = %{multi_weapon_fighter() | conditions: [%{name: "paralyzed"}]}
      world2 = world_with([paralyzed, goblin("Goblin 1"), goblin("Goblin 2")])
      assert :direct == ActionChoice.analyze("Ataco con todo", world2, "Thane")
    end
  end

  describe "spells" do
    test "generic spell switches targets dynamically by selected spell and supports upcasting" do
      lyra = multi_spell_caster(concentrating: "hunter's mark")
      thane = %{Archetypes.fighter() | name: "Thane", hp: 5, max_hp: 12}

      world =
        world_with([lyra, thane, goblin("Goblin 1"), goblin("Goblin 2")],
          spell_slots: %{"Lyra" => %{1 => 2, 2 => 1}}
        )

      assert {:choose, choice} = ActionChoice.analyze("Lanzo un hechizo", world, "Lyra")
      assert choice.kind == :spell
      assert choice.needs_item?
      # Mixed scopes (hostile + ally + none): no targets shown until spell is picked.
      assert ActionChoice.current_targets(choice) == []

      # Concentration warning shown on concentration spells.
      bless = Enum.find(choice.item_options, &(&1.key == "bless"))
      assert bless.concentration
      assert bless.concentration_warning =~ "Romperá concentración"

      # Picking an offensive spell shows hostile targets and upcast slots.
      choice = ActionChoice.select_item(choice, "spell:magic missile")
      assert choice.selected_slot == 1
      assert Enum.map(ActionChoice.current_targets(choice), & &1.name) == ["Goblin 1", "Goblin 2"]
      refute ActionChoice.ready?(choice)

      choice =
        choice
        |> ActionChoice.select_slot(2)
        |> ActionChoice.select_target("Goblin 2")

      assert ActionChoice.ready?(choice)

      assert ActionChoice.compose(choice) ==
               "Lanzo un hechizo (Proyectil mágico a nivel 2 contra Goblin 2)"

      # Switching to Cure Wounds switches targets to allies (wounded Thane first) and clears goblin target.
      choice = ActionChoice.select_item(choice, "spell:cure wounds")
      assert choice.selected_target == nil
      assert Enum.map(ActionChoice.current_targets(choice), & &1.name) == ["Thane", "Lyra"]
      choice = ActionChoice.select_target(choice, "Thane")

      assert ActionChoice.compose(choice) ==
               "Lanzo un hechizo (Curar heridas a nivel 2 sobre Thane)"

      # Switching to Shield (Self) requires no target at all.
      choice = ActionChoice.select_item(choice, "spell:shield")
      assert ActionChoice.current_targets(choice) == []
      assert ActionChoice.ready?(choice)
    end

    test "named offensive spell with multiple enemies asks only for target; AoE and self spells go direct" do
      lyra = multi_spell_caster()

      sleep = %Spell{
        name: "sleep",
        level: 1,
        kind: :automatic,
        casting_ability: :int,
        dice: "5d8"
      }

      lyra = %{lyra | spells: [sleep | lyra.spells]}

      world =
        world_with([lyra, goblin("Goblin 1"), goblin("Goblin 2")],
          spell_slots: %{"Lyra" => %{1 => 2}}
        )

      assert {:choose, choice} = ActionChoice.analyze("Lanzo Proyectil mágico", world, "Lyra")
      assert choice.kind == :target
      assert choice.fixed_item_label == "Proyectil mágico"
      assert Enum.map(ActionChoice.current_targets(choice), & &1.name) == ["Goblin 1", "Goblin 2"]

      assert :direct == ActionChoice.analyze("Lanzo Dormir", world, "Lyra")
      assert :direct == ActionChoice.analyze("Lanzo Escudo", world, "Lyra")
    end

    test "self-healing intent skips ally target selection; raging caster bypasses selector" do
      lyra = multi_spell_caster()
      thane = %{Archetypes.fighter() | name: "Thane", hp: 5, max_hp: 12}

      world =
        world_with([lyra, thane],
          phase: :exploration,
          spell_slots: %{"Lyra" => %{1 => 2}}
        )

      assert :direct == ActionChoice.analyze("Me curo", world, "Lyra")
      assert :direct == ActionChoice.analyze("Curo a Thane", world, "Lyra")

      assert {:choose, choice} = ActionChoice.analyze("Curo con magia", world, "Lyra")
      assert choice.kind == :target
      assert Enum.map(ActionChoice.current_targets(choice), & &1.name) == ["Thane", "Lyra"]

      raging = multi_spell_caster(raging: true)
      world_raging = world_with([raging, goblin("Goblin 1"), goblin("Goblin 2")])
      assert :direct == ActionChoice.analyze("Lanzo un hechizo", world_raging, "Lyra")
    end

    test "Shield is disabled outside combat and cantrip intent filters to cantrips" do
      lyra = multi_spell_caster()

      world =
        world_with([lyra, goblin("Goblin 1")],
          phase: :exploration,
          spell_slots: %{"Lyra" => %{1 => 2}}
        )

      assert {:choose, choice} = ActionChoice.analyze("Lanzo un hechizo", world, "Lyra")
      shield = Enum.find(choice.item_options, &(&1.key == "shield"))
      assert shield.disabled?
      assert shield.reason =~ "combate"

      # Only 1 cantrip -> goes direct against single goblin.
      assert :direct == ActionChoice.analyze("Lanzo un truco al goblin", world, "Lyra")
    end
  end

  describe "potions" do
    test "drinking a generic potion with multiple tiers asks which potion" do
      fighter = %{
        Archetypes.fighter()
        | inventory: [
            %Item{name: "potion of healing", kind: :consumable, qty: 2},
            %Item{name: "potion of greater healing", kind: :consumable, qty: 1}
          ]
      }

      world = world_with([fighter, goblin("Goblin")])

      assert {:choose, choice} = ActionChoice.analyze("Bebo una poción", world, "Thane")
      assert choice.kind == :potion

      assert Enum.map(choice.item_options, & &1.key) == [
               "potion of healing",
               "potion of greater healing"
             ]

      choice = ActionChoice.select_item(choice, "potion:potion of greater healing")
      assert ActionChoice.ready?(choice)
      assert ActionChoice.compose(choice) == "Bebo una poción (Poción de curación mayor)"

      assert :direct == ActionChoice.analyze("Bebo una poción mayor", world, "Thane")
    end

    test "giving a potion without naming an ally asks for both potion and ally" do
      fighter = %{
        Archetypes.fighter()
        | inventory: [
            %Item{name: "potion of healing", kind: :consumable, qty: 1},
            %Item{name: "potion of greater healing", kind: :consumable, qty: 1}
          ]
      }

      lyra = %{Archetypes.wizard() | name: "Lyra", hp: 0, max_hp: 8}
      world = world_with([fighter, lyra, goblin("Goblin")])

      assert {:choose, choice} = ActionChoice.analyze("Le doy una poción", world, "Thane")
      assert choice.kind == :potion
      assert Enum.map(ActionChoice.current_targets(choice), & &1.name) == ["Lyra", "Thane"]
      assert hd(ActionChoice.current_targets(choice)).downed?

      choice =
        choice
        |> ActionChoice.select_item("potion:potion of healing")
        |> ActionChoice.select_target("Lyra")

      assert ActionChoice.compose(choice) == "Le doy una poción (Poción de curación para Lyra)"
    end
  end

  describe "english locale, refresh and validation" do
    test "composes English declarations cleanly" do
      I18n.put_locale(:en)
      world = world_with([multi_weapon_fighter(), goblin("Goblin 1"), goblin("Goblin 2")])

      assert {:choose, choice} = ActionChoice.analyze("I attack with everything", world, "Thane")

      choice =
        choice
        |> ActionChoice.select_item("weapon:longsword")
        |> ActionChoice.select_target("Goblin 1")

      assert ActionChoice.compose(choice) ==
               "I attack with everything (with Longsword against Goblin 1)"
    end

    test "refresh drops slain targets and closes when the actor drops to 0 HP" do
      world = world_with([multi_weapon_fighter(), goblin("Goblin 1"), goblin("Goblin 2")])

      {:choose, choice} = ActionChoice.analyze("Ataco con todo", world, "Thane")

      choice =
        choice
        |> ActionChoice.select_item("weapon:longsword")
        |> ActionChoice.select_target("Goblin 2")

      # Goblin 2 dies
      dead_goblin_world = put_in(world.characters["Goblin 2"].hp, 0)
      assert {:ok, refreshed} = ActionChoice.refresh(choice, dead_goblin_world, "Thane")
      assert refreshed.selected_item == "weapon:longsword"
      assert refreshed.selected_target == nil
      assert ActionChoice.current_targets(refreshed) == []

      # Refresh when narrowed to 1 usable weapon AND 1 living enemy drops dead target too.
      narrowed_world =
        dead_goblin_world
        |> put_in([Access.key!(:characters), "Thane", Access.key!(:weapons)], [
          hd(multi_weapon_fighter().weapons)
        ])

      assert {:ok, refreshed_narrow} = ActionChoice.refresh(choice, narrowed_world, "Thane")
      assert refreshed_narrow.selected_target == nil
      assert Enum.map(refreshed_narrow.targets_by_scope.hostile, & &1.name) == ["Goblin 1"]

      # Actor drops to 0 HP -> closes
      downed_world = put_in(world.characters["Thane"].hp, 0)
      assert :close == ActionChoice.refresh(refreshed, downed_world, "Thane")
    end

    test "ignores forged item, slot and target selections" do
      world = world_with([multi_weapon_fighter(), goblin("Goblin 1"), goblin("Goblin 2")])
      {:choose, choice} = ActionChoice.analyze("Ataco con todo", world, "Thane")

      forged =
        choice
        |> ActionChoice.select_item("weapon:nuclear_bomb")
        |> ActionChoice.select_slot(9)
        |> ActionChoice.select_target("Dragon")

      assert forged.selected_item == nil
      assert forged.selected_slot == nil
      assert forged.selected_target == nil
      refute ActionChoice.ready?(forged)
    end
  end
end
