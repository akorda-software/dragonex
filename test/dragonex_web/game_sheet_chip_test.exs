defmodule DragonexWeb.GameSheetChipTest do
  use DragonexWeb.ConnCase, async: false
  @moduletag :capture_log

  import Dragonex.Test.Harness
  alias Dragonex.{Accounts, Archetypes, Game, Games, I18n, Item, Spell, World}
  alias Dragonex.Heroes.{Equipment, Spells}
  alias DragonexWeb.GameLive.{Components, SheetChip}
  alias ExAgent.Models.Test

  defp spell(name), do: Spells.to_character_spell(Spells.get(name), :int)

  defp sheet(pc, slots \\ nil) do
    tracked = if slots, do: %{pc.name => slots}, else: %{}
    world = World.new(characters: %{pc.name => pc}, spell_slots: tracked)

    render_component(&Components.detail_sheet/1, card: pc, world: world)
    |> LazyHTML.from_fragment()
  end

  defp attr(html, selector, name), do: LazyHTML.query(html, selector) |> LazyHTML.attribute(name)

  test "weapon profiles, localized spell data, cantrip scaling and untargeted drafts" do
    pc = %{Archetypes.wizard() | level: 5}
    sword = SheetChip.weapon(Equipment.weapon("longsword"))

    assert {sword.icon, sword.meta, sword.phrase} ==
             {"swords", "1d8 cortante", "Ataco con Espada larga a "}

    assert SheetChip.weapon(Equipment.weapon("rapier")).effect =~ "Sutil"
    assert SheetChip.weapon(hd(Dragonex.Monsters.wolf().weapons)).label == "Mordisco"

    assert SheetChip.weapon(%{Equipment.weapon("dagger") | name: "Filo de Aina"}).label ==
             "Filo de Aina"

    bolt = SheetChip.spell(hd(pc.spells), pc, nil)
    assert bolt.label == "Rayo ígneo"
    assert bolt.badge == "T"
    assert bolt.meta =~ "Truco · Ataque · 2d10 fuego"
    assert bolt.effect =~ "Lanzas"
    assert SheetChip.spell(spell("cure wounds"), pc, nil).icon == "heart"
    assert SheetChip.spell(spell("shield"), pc, nil).phrase == "Lanzo Escudo"
    assert SheetChip.spell(spell("magic missile"), pc, nil).meta =~ "3d4+3 fuerza"
    assert SheetChip.spell(spell("false life"), pc, nil).phrase == "Lanzo Falsa vida"
    assert SheetChip.spell(spell("fireball"), pc, nil).meta =~ "Salvación DES · 8d6 fuego"
    assert SheetChip.spell(spell("mage hand"), pc, nil).meta =~ "Utilidad"
    lights = SheetChip.spell(spell("dancing lights"), pc, nil)
    assert lights.icon == "orb"
    assert lights.concentration and lights.meta =~ "Concentración"

    I18n.with_locale(:en, fn ->
      bow = SheetChip.weapon(Equipment.weapon("longbow"))
      assert bow.icon == "bow"
      assert bow.effect == "Ranged · Ammunition"
      assert bow.phrase == "I attack with Longbow at "
      missile = SheetChip.spell(spell("magic missile"), pc, nil)
      assert missile.icon == "fire"
      assert missile.badge == "L1"
      assert missile.meta == "Level 1 · Automatic · 3d4+3 force"
      assert missile.effect =~ "You create three"
      assert missile.phrase == "I cast Magic Missile at "
      assert SheetChip.spell(spell("shield"), pc, nil).phrase == "I cast Shield"
      assert SheetChip.spell(spell("bless"), pc, nil).meta =~ "Concentration"
    end)
  end

  test "the whole spell catalogue has localized, bounded descriptions and concentration badges" do
    pc = Archetypes.wizard()

    for data <- Spells.all(), locale <- [:es, :en] do
      spell = Spells.to_character_spell(data, :int)
      info = I18n.with_locale(locale, fn -> SheetChip.spell(spell, pc, nil) end)
      assert info.label != ""
      assert String.length(info.effect) in 1..221
      assert info.concentration == data[:concentration]
      assert info.icon in ~w(heart fire orb shield)
    end
  end

  test "chips escape authored text and retain custom spell effects" do
    custom = %Spell{name: ~s(Señal "norte"), kind: :automatic, level: 0, effect: "<b>Brilla</b>"}
    item = %Item{kind: :gear, name: ~s(Nota "luz" <img>), qty: 3}
    html = sheet(%{Archetypes.wizard() | spells: [custom], inventory: [item]})
    assert attr(html, ".sheet-spells button", "data-effect") == ["<b>Brilla</b>"]
    assert attr(html, ".inventory-list button", "data-insert") == [~s(Uso Nota "luz" <img>)]
    assert Enum.empty?(LazyHTML.query(html, ".sheet-chip img, .sheet-chip b"))
  end

  test "spell buttons respect higher and pact slots, legacy sheets, rage and wild shape" do
    pc = Archetypes.wizard()
    enabled = ".sheet-spells button[data-insert]"
    blocked = ".sheet-spells button[aria-disabled=true]"

    for slots <- [nil, %{1 => 1}, %{1 => 0, 2 => 1}] do
      assert length(attr(sheet(pc, slots), enabled, "data-insert")) == length(pc.spells)
    end

    pact = %{pc | class: "warlock", level: 5, spells: [spell("shield"), spell("fireball")]}
    assert length(attr(sheet(pact, %{3 => 1}), enabled, "data-insert")) == 2
    assert attr(sheet(pact, %{1 => 1}), enabled, "data-insert") == ["Lanzo Escudo"]

    for slots <- [%{}, %{1 => 0, 3 => 0}] do
      html = sheet(pc, slots)
      assert length(attr(html, enabled, "data-insert")) == 3
      assert attr(html, blocked, "data-reason") == List.duplicate("Sin casillas disponibles", 2)
      assert attr(html, blocked, "data-insert") == []
    end

    for {pc, reason} <- [
          {%{pc | wild_shape: %{beast: "wolf"}}, "forma original"},
          {%{pc | raging: true}, "Furia"}
        ] do
      html = sheet(pc, %{1 => 1})
      assert attr(html, enabled, "data-insert") == []
      reasons = attr(html, blocked, "data-reason")
      assert length(reasons) == length(pc.spells) and Enum.all?(reasons, &(&1 =~ reason))
    end
  end

  test "actual inventory stacks control the potion roll and contextual icons" do
    for {name, dice} <- [
          {"Potion of Healing", "2d4+2"},
          {"poción de curación mayor", "4d4+4"},
          {"superior healing potion", "8d4+8"},
          {"poción suprema de curación", "10d4+20"}
        ] do
      item = %Item{kind: :gear, name: name, qty: 2}
      info = SheetChip.item(item)
      assert info.icon == "potion"
      assert info.meta == "#{dice} PG · ×2"
      assert info.phrase =~ "Bebo mi Poción de curación"
      assert info.effect =~ "reanima a 0 PG"

      I18n.with_locale(:en, fn ->
        info = SheetChip.item(item)
        assert info.meta == "#{dice} HP · ×2"
        assert info.phrase =~ "I drink my Potion of"
        assert info.effect =~ "revives at 0 HP"
      end)
    end

    for {kind, name, icon} <- [
          {:gear, "Llave de cobre", "key"},
          {:gear, "torch", "torch"},
          {:gear, "Libro de cuentas", "book"},
          {:gear, "scroll", "scroll"},
          {:weapon, "dagger", "swords"},
          {:armor, "shield", "shield"},
          {:gear, "Espada larga", "swords"},
          {:gear, "Dagas", "swords"},
          {:gear, "chain mail", "shield"},
          {:gear, "mayor", "bag"},
          {:consumable, "elixir", "potion"}
        ] do
      item = SheetChip.item(%Item{name: name, qty: 1, kind: kind})
      assert item.icon == icon
      assert item.phrase == "Uso " <> item.label
      assert item.meta =~ "×1"
    end
  end

  test "each limited resource carries its actual status, action, recharge and localized draft" do
    for {class, key, phrase, en} <- [
          {"fighter", "second-wind", "Uso Segundo aliento", "I use Second Wind"},
          {"fighter", "action-surge", "Uso Oleada de acción", "I use Action Surge"},
          {"fighter", "indomitable", "Uso Indomable", "I use Indomitable"},
          {"fighter", "breath-weapon", "Uso Aliento de dragón contra ",
           "I use Breath Weapon against "},
          {"barbarian", "relentless-endurance", "Uso Resistencia implacable",
           "I use Relentless Endurance"},
          {"barbarian", "rage", "Entro en Furia", "I enter Rage"},
          {"cleric", "channel-divinity", "Uso Canalizar divinidad", "I use Channel Divinity"},
          {"wizard", "arcane-recovery", "Uso Recuperación arcana", "I use Arcane Recovery"},
          {"monk", "ki", "Uso Ki", "I use Ki"},
          {"sorcerer", "sorcery_points", "Uso Puntos de hechicería", "I use Sorcery points"},
          {"paladin", "lay_on_hands_pool", "Uso Imposición de manos sobre ",
           "I use Lay on Hands on "},
          {"paladin", "divine_sense_uses", "Uso Sentido divino", "I use Divine Sense"},
          {"bard", "bardic_inspiration_uses", "Doy Inspiración bárdica a ",
           "I give Bardic Inspiration to "},
          {"druid", "wild_shape_uses", "Uso Forma salvaje", "I use Wild Shape"}
        ] do
      race = if class == "barbarian", do: "half-orc", else: "dragonborn"

      pc = %{
        Archetypes.fighter()
        | class: class,
          race: race,
          level: 9,
          ki: 2,
          sorcery_points: 3,
          lay_on_hands_pool: 2,
          divine_sense_uses: 1,
          bardic_inspiration_uses: 1,
          wild_shape_uses: 1
      }

      html = sheet(pc)
      selector = "[data-resource=#{key}] button"
      assert attr(html, selector, "data-insert") == [phrase]
      assert [meta] = attr(html, selector, "data-meta")
      assert meta =~ " · Descanso "
      assert [effect] = attr(html, selector, "data-effect")
      assert String.length(effect) > 10

      assert attr(html, selector, "data-state") == [
               LazyHTML.text(LazyHTML.query(html, "[data-resource=#{key}] dd"))
             ]

      assert length(attr(html, selector <> " .px", "class")) == 1

      I18n.with_locale(:en, fn ->
        english = sheet(pc)
        assert attr(english, selector, "data-insert") == [en]
        refute attr(english, selector, "data-effect") == [effect]
      end)
    end
  end

  test "spent resources remain focusable for their reason and bard recharge changes at level five" do
    bard = %{
      Archetypes.fighter()
      | class: "bard",
        level: 4,
        race: "dragonborn",
        breath_weapon_used: true
    }

    html = sheet(bard)
    disabled = ".sheet-ability button[aria-disabled=true]"
    assert length(attr(html, disabled, "data-reason")) == 2
    assert attr(html, disabled, "data-insert") == []
    assert Enum.empty?(LazyHTML.query(html, ".sheet-ability button[disabled]"))
    selector = "[data-resource=bardic_inspiration_uses] button"
    assert attr(html, selector, "data-meta") == ["Acción adicional · Descanso largo"]

    assert attr(sheet(%{bard | level: 5}), selector, "data-meta") ==
             ["Acción adicional · Descanso corto o largo"]
  end

  defp table(status, script \\ []) do
    Dragonex.Test.Sandbox.start_shared!()

    {:ok, user} =
      Accounts.register(%{
        email: "chips-#{Ecto.UUID.generate()}@dragonex.test",
        password: "password123",
        display_name: "Mara"
      })

    {:ok, game} =
      Games.create_game(
        user_id: user.id,
        locale: "en",
        roster: [
          {Archetypes.wizard(), :human},
          {Archetypes.fighter(), :ai},
          {Dragonex.Monsters.goblin(), :ai}
        ]
      )

    {:ok, world} = World.consume_slot("Lyra", 1).(Games.load_world(game))
    {:ok, _} = Games.save_state(game.id, world, "Lyra", 1, status)
    {:ok, pid} = Game.ensure_started(game.id, model: %Test{script: script}, roller: fn _ -> 1 end)
    conn = build_conn() |> Plug.Test.init_test_session(%{}) |> DragonexWeb.UserAuth.log_in(user)
    {:ok, view, _} = live(conn, "/games/#{game.id}")
    {:ok, dm, _} = live(conn, "/games/#{game.id}?as=dm")
    {pid, view, dm}
  end

  test "only the viewer's live PC can insert, and spending the last slot disables both views" do
    {pid, view, dm} =
      table(:paused, [
        tool_calls([
          call("cast_spell", %{
            "caster" => "Lyra",
            "spell" => "magic missile",
            "target" => "goblin"
          })
        ]),
        narration("Three darts strike the goblin."),
        narration("The goblin stumbles.")
      ])

    for own <- [".game-rail-left .mine", ".mobile-player-sheet"] do
      assert has_element?(view, own <> " button[data-insert='I cast Magic Missile at ']")
      assert has_element?(view, own <> " button[data-insert='I cast Shield']")
    end

    refute has_element?(view, ".sheet-details button.sheet-chip")
    assert has_element?(view, ".sheet-details span.sheet-chip[tabindex='0']", "Longsword")
    refute has_element?(dm, "[data-insert], button.sheet-chip")
    assert has_element?(dm, ".sheet-details span.sheet-chip[data-meta]", "Magic Missile")

    assert :ok = Game.resume(pid)
    assert :ok = Game.await_turn(pid, "Lyra")
    assert {:ok, :resolving} = Game.declare(pid, "Lyra", "I cast Magic Missile at the goblin.")
    assert :ok = Game.await(pid, &(&1.world.spell_slots["Lyra"][1] == 0))

    for table <- [view, dm] do
      assert has_element?(
               table,
               ".sheet-chip[data-reason='No spell slots available']",
               "Magic Missile"
             )

      refute has_element?(table, "button[data-insert='I cast Shield']")
    end

    assert has_element?(view, "button[aria-disabled=true]", "Shield")
    assert has_element?(view, "button[data-insert]", "Fire Bolt")
  end

  test "a finished game keeps inspection without draft controls" do
    {_pid, view, _dm} = table(:ended)
    assert has_element?(view, "#player-input-text[disabled]")
    assert has_element?(view, ".mine span.sheet-chip[tabindex='0']", "Magic Missile")
    refute has_element?(view, "[data-insert], button.sheet-chip")
  end
end
