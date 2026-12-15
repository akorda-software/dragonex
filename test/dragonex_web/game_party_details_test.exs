defmodule DragonexWeb.GamePartyDetailsTest do
  use DragonexWeb.ConnCase, async: false
  @moduletag :capture_log

  import Dragonex.Test.Harness
  alias Dragonex.{Accounts, Archetypes, Character, Game, Games, I18n, Item, TurnBudget, World}
  alias DragonexWeb.GameLive.Components
  alias ExAgent.Models.Test

  setup do
    Dragonex.Test.Sandbox.start_shared!()
    %{owner: player()}
  end

  defp player do
    {:ok, user} =
      Accounts.register(%{
        email: "sheets-#{Ecto.UUID.generate()}@dragonex.test",
        password: "password123",
        display_name: "Jugador"
      })

    conn = build_conn() |> Plug.Test.init_test_session(%{}) |> DragonexWeb.UserAuth.log_in(user)
    %{user: user, conn: conn}
  end

  defp game(owner, pc, others, guest \\ nil) do
    {:ok, game} =
      Games.create_game(
        title: "El paso de la luna",
        user_id: owner.user.id,
        open_slots: if(guest, do: 1, else: 0),
        roster: [{pc, :human} | Enum.map(others, &{&1, :ai})]
      )

    if guest do
      {player, sheet} = guest
      {:ok, joined} = Games.join_game(game, player.user, sheet)
      joined
    else
      game
    end
  end

  defp paused(game, world, actor, script \\ []) do
    {:ok, _} = Games.save_state(game.id, world, actor, world.round, :paused)
    {:ok, pid} = Game.ensure_started(game.id, model: %Test{script: script}, roller: fn _ -> 1 end)
    pid
  end

  defp table(player, game, suffix \\ "") do
    {:ok, view, _} = live(player.conn, "/games/#{game.id}#{suffix}")
    view
  end

  # Hold the model before the next response. The UI must have received the
  # committed rule's update before any narration or turn handoff can help.
  defp gate(tag, response) do
    test = self()

    fn _, _ ->
      send(test, {tag, self()})
      receive do: (:proceed -> response)
    end
  end

  defp checkpoint(tag) do
    assert_receive {^tag, run}, 3_000
    run
  end

  defp step(run, tag) do
    send(run, :proceed)
    checkpoint(tag)
  end

  defp ability(tool, actor, args \\ %{}) do
    gate(tool, tool_calls([call(tool, Map.put(args, "who", actor))]))
  end

  defp finish, do: gate(:done, narration("El paso está despejado."))

  defp restart(pid, game) do
    :ok = Game.pause(pid)
    world = Game.world(pid)
    assert Games.load_world(Games.get_game(game.id)) == world
    assert {:ok, reopened} = Game.restart(game.id, model: %Test{})
    assert Game.world(reopened) == world
  end

  defp resource(view, name, key, value, spent \\ false) do
    selector = "[data-character='#{name}'] [data-resource='#{key}'] dd"
    assert has_element?(view, selector, value)
    assert has_element?(view, selector <> ".resource-spent") == spent
  end

  test "uses unlock by class, level and race even for presets lacking feature strings" do
    for {class, level, race, keys} <- [
          {"fighter", 1, "human", ~w(second-wind)},
          {"fighter", 2, "human", ~w(second-wind action-surge)},
          {"fighter", 8, "Dragonborn", ~w(second-wind action-surge breath-weapon)},
          {"fighter", 9, "half-orc",
           ~w(second-wind action-surge indomitable relentless-endurance)},
          {"cleric", 1, "elf", []},
          {"cleric", 2, "human", ~w(channel-divinity)},
          {"wizard", 1, "dragonborn", ~w(arcane-recovery breath-weapon)},
          {"rogue", 20, "orc", []},
          {"barbarian", 1, "half-orc", ~w(relentless-endurance rage)}
        ] do
      pc = Character.new(name: "Sol", race: race, class: class, level: level)
      w = World.new(characters: %{pc.name => pc}) |> World.init_spell_slots()
      html = render_component(&Components.sheet_resources/1, card: pc, world: w)

      ids =
        html
        |> LazyHTML.from_fragment()
        |> LazyHTML.query("div[data-resource]")
        |> LazyHTML.attribute("data-resource")
        |> Enum.reject(&String.starts_with?(&1, ["hit-dice", "spell-slot-"]))

      assert ids == keys
    end
  end

  test "a missing tracked tier is spent while a funded extra slot remains available" do
    pc = Character.new(name: "Sol", class: "sorcerer", level: 3)
    world = World.new(characters: %{pc.name => pc}, spell_slots: %{pc.name => %{1 => 5}})
    refute World.has_slot?(world, pc.name, 2)

    for component <- [&Components.detail_sheet/1, &Components.sheet/1] do
      html = render_component(component, card: pc, world: world) |> LazyHTML.from_fragment()

      assert LazyHTML.query(html, "[data-resource=spell-slot-1] dd") |> LazyHTML.text() =~
               "5 disponibles"

      assert LazyHTML.query(html, "[data-resource=spell-slot-2] .resource-spent")
             |> LazyHTML.text() =~ "0/2 disponibles"
    end
  end

  test "rage tracks remaining uses through each capacity increase, including a spent active rage" do
    for {level, maximum} <- [{1, 2}, {2, 2}, {3, 3}, {6, 4}, {12, 5}, {17, 6}, {20, 6}] do
      pc = Character.new(name: "Alba", class: "barbarian", level: level, rage_uses_used: 1)
      world = World.new(characters: %{pc.name => pc})
      html = render_component(&Components.sheet_resources/1, card: pc, world: world)
      assert html =~ "#{maximum - 1}/#{maximum} disponibles"

      spent = %{pc | rage_uses_used: maximum, raging: true}
      live = put_in(world.characters[pc.name], spent)
      html = render_component(&Components.sheet_resources/1, card: pc, world: live)
      assert html =~ "Furia activa"
      assert html =~ "0/#{maximum} disponibles"
      assert html =~ "resource-spent"
    end
  end

  test "English labels, pact slots and locked half-caster levels follow the live sheet" do
    I18n.with_locale(:en, fn ->
      for {class, level, race, labels} <- [
            {"fighter", 9, "half-orc",
             ["Second Wind", "Action Surge", "Indomitable", "Relentless Endurance"]},
            {"wizard", 1, "dragonborn", ["Arcane Recovery", "Breath Weapon"]},
            {"warlock", 3, "human", ["Pact slots", "2/2 available"]},
            {"cleric", 2, "elf", ["Channel Divinity"]},
            {"paladin", 1, "human", ["Divine Sense"]}
          ] do
        pc = Character.new(name: "Sol", race: race, class: class, level: level)
        world = World.new(characters: %{pc.name => pc}) |> World.init_spell_slots()
        html = render_component(&Components.sheet/1, card: pc, world: world)
        assert html =~ "Full sheet"
        for label <- labels, do: assert(html =~ label)
        if class == "paladin", do: refute(html =~ "spell-reserve-label")
      end
    end)
  end

  test "class actions update the owner's sheet and the party before narration and after restart",
       %{owner: owner} do
    fighter = %{Archetypes.fighter() | hp: 4, level: 2}

    barb =
      Character.new(
        name: "Sol",
        class: "barbarian",
        level: 3,
        hp: 20,
        max_hp: 20,
        rage_uses_used: 2
      )

    priest = Character.new(name: "Cora", class: "cleric", level: 2, hp: 16, max_hp: 16)
    ogre = Character.new(name: "Ogro", side: "enemy", hp: 70, max_hp: 70)
    game = game(owner, fighter, [barb, priest, Archetypes.wizard(), ogre])
    {:ok, w} = World.consume_slot("Lyra", 1).(Games.load_world(game))

    script = [
      ability("second_wind", "Thane"),
      ability("action_surge", "Thane", %{"target" => "Ogro", "weapon" => "longsword"}),
      ability("start_rage", "Sol"),
      ability("turn_undead", "Cora"),
      ability("arcane_recovery", "Lyra"),
      finish()
    ]

    pid = paused(game, w, "dm", script)
    player = table(owner, game)
    dm = table(owner, game, "?as=dm")

    for view <- [player, dm] do
      resource(view, "Thane", "second-wind", "Disponible")
      resource(view, "Thane", "action-surge", "Disponible")
      resource(view, "Sol", "rage", "1/3 disponibles")
      resource(view, "Cora", "channel-divinity", "Disponible")
      resource(view, "Lyra", "arcane-recovery", "Disponible")
      resource(view, "Lyra", "spell-slot-1", "1/2 disponibles")
    end

    :ok = Game.resume(pid)
    run = checkpoint("second_wind") |> step("action_surge")
    resource(player, "Thane", "second-wind", "Gastado", true)
    assert has_element?(dm, "[data-character=Thane] .card-stats", "HP 7/12")
    run = step(run, "start_rage")
    resource(dm, "Thane", "action-surge", "Gastado", true)
    run = step(run, "turn_undead")
    resource(player, "Sol", "rage", "0/3 disponibles", true)
    run = step(run, "arcane_recovery")
    resource(player, "Cora", "channel-divinity", "Gastado", true)
    step(run, :done)
    resource(player, "Lyra", "arcane-recovery", "Gastado", true)
    restart(pid, game)

    for view <- [player, dm, table(owner, game)] do
      resource(view, "Thane", "second-wind", "Gastado", true)
      resource(view, "Thane", "action-surge", "Gastado", true)
      resource(view, "Sol", "rage", "0/3 disponibles", true)
      assert has_element?(view, "[data-resource=rage] dt", "Furia activa")
      resource(view, "Cora", "channel-divinity", "Gastado", true)
      resource(view, "Lyra", "arcane-recovery", "Gastado", true)
      resource(view, "Lyra", "spell-slot-1", "2/2 disponibles")
    end
  end

  test "one breath updates the dragonborn and a failed save spends both fighter defenses live",
       %{owner: owner} do
    # A roll of one fails the save twice. Two points of damage would drop
    # this half-orc to zero, triggering Relentless Endurance on the same hit.
    fighter = %{Archetypes.fighter() | race: "half-orc", hp: 2, level: 9}
    dragon = %{Archetypes.wizard() | race: "dragonborn"}
    game = game(owner, fighter, [dragon])
    script = [ability("breath_weapon", "Lyra", %{"target" => "Thane"}), finish()]
    pid = paused(game, Games.load_world(game), "Lyra", script)
    view = table(owner, game)
    dm = table(owner, game, "?as=dm")
    resource(view, "Lyra", "breath-weapon", "Disponible")
    resource(view, "Thane", "indomitable", "Disponible")
    resource(view, "Thane", "relentless-endurance", "Disponible")
    :ok = Game.resume(pid)
    checkpoint("breath_weapon") |> step(:done)

    check = fn screen ->
      resource(screen, "Lyra", "breath-weapon", "Gastado", true)
      resource(screen, "Thane", "indomitable", "Gastado", true)
      resource(screen, "Thane", "relentless-endurance", "Gastado", true)
      assert has_element?(screen, "[data-character=Thane] .card-stats", "HP 1/12")
    end

    check.(view)
    check.(dm)
    restart(pid, game)
    check.(table(owner, game))
  end

  test "a live grant, loss, XP, level and scene propagate to all three views", %{owner: owner} do
    guest = player()
    pc = %{Archetypes.fighter() | inventory: [%Item{kind: :gear, name: "llave", qty: 1}]}
    game = game(owner, Archetypes.wizard(), [], {guest, pc})

    script = [
      ability("grant_item", pc.name, %{
        "item" => "Poción de curación",
        "quantity" => 2,
        "source" => "cofre"
      }),
      ability("remove_item", pc.name, %{
        "item" => "llave",
        "quantity" => 1,
        "recipient" => "posadero"
      }),
      ability("grant_xp", pc.name, %{"amount" => 470}),
      gate(
        :scene,
        tool_calls([call("set_scene", %{"narration" => "La luz alcanza el molino de piedra."})])
      ),
      finish()
    ]

    pid = paused(game, Games.load_world(game), "dm", script)
    player = table(guest, game)
    observers = [table(owner, game), table(owner, game, "?as=dm")]
    views = [player | observers]
    inv = "[data-character=Thane] .inventory-list"

    for view <- views do
      assert has_element?(view, inv, "Llave")
      refute has_element?(view, inv, "Poción")
    end

    :ok = Game.resume(pid)
    run = checkpoint("grant_item") |> step("remove_item")

    for view <- views do
      assert has_element?(view, inv, "Poción de curación")
      assert has_element?(view, inv <> " .inventory-quantity", "×2")
    end

    run = step(run, "grant_xp")
    for view <- views, do: refute(has_element?(view, inv, "Llave"))
    run = step(run, :scene)

    for view <- views,
        do: assert(has_element?(view, "[data-character=Thane] .sheet-xp", "470 / 300 XP"))

    for view <- observers, do: refute(has_element?(view, ".level-up"))
    player |> element(".game-rail-left .level-up") |> render_click()

    for view <- views do
      assert has_element?(view, "[data-character=Thane] .card-sub", "nivel 2")
      resource(view, "Thane", "action-surge", "Disponible")
    end

    step(run, :done)
    for view <- views, do: assert(has_element?(view, "#scene-strip", "molino de piedra"))
    restart(pid, game)
    assert has_element?(table(owner, game), inv, "Poción de curación")
  end

  test "a potion and a spell update both players and the DM between combat actions",
       %{owner: owner} do
    guest = player()
    potion = %Item{kind: :gear, name: "Poción de curación", qty: 2}
    fighter = %{Archetypes.fighter() | hp: 2, inventory: [potion]}
    ogre = Character.new(name: "Ogro", side: "enemy", hp: 40, max_hp: 40)
    game = game(owner, fighter, [ogre], {guest, Archetypes.wizard()})
    {:ok, w} = World.begin_combat(["Thane", "Lyra", "Ogro"]).(Games.load_world(game))
    {:ok, w} = World.set_current_combatant("Thane").(w)

    script = [
      ability("use_potion", "Thane", %{"item" => "healing potion"}),
      gate(:drank, narration("El frasco queda vacío.")),
      tool_calls([
        call("cast_spell", %{"caster" => "Lyra", "spell" => "magic missile", "target" => "Ogro"})
      ]),
      finish()
    ]

    pid = paused(game, w, "Thane", script)
    player = table(owner, game)
    other = table(guest, game)
    dm = table(owner, game, "?as=dm")
    views = [player, other, dm]
    inv = "[data-character=Thane] .inventory-quantity"
    :ok = Game.resume(pid)
    :ok = Game.await_turn(pid, "Thane")

    for view <- views do
      assert has_element?(view, inv, "×2")
      assert has_element?(view, "[data-character=Thane] .card-stats", "HP 2/12")
      resource(view, "Lyra", "spell-slot-1", "2/2 disponibles")
    end

    assert {:ok, :resolving} = Game.declare(pid, "Thane", "Bebo una poción de curación.")
    run = checkpoint("use_potion") |> step(:drank)

    for view <- views do
      assert has_element?(view, inv, "×1")
      assert has_element?(view, "[data-character=Thane] .card-stats", "HP 6/12")
      assert has_element?(view, "[data-character=Thane] .econ.is-spent", "Acción")
    end

    send(run, :proceed)
    :ok = Game.await_turn(pid, "Lyra")
    assert has_element?(player, ".game-rail-right > .sheet .your-turn", "Lyra")
    refute has_element?(dm, "[data-character=Thane] .acting-tag")
    assert {:ok, :resolving} = Game.declare(pid, "Lyra", "Lanzo Proyectil mágico contra Ogro.")
    checkpoint(:done)

    for view <- views do
      resource(view, "Lyra", "spell-slot-1", "1/2 disponibles")
      assert has_element?(view, "[data-character=Lyra] .econ.is-spent", "Acción")
      assert has_element?(view, ".combatant.side-enemy .ct-stats", "HP 34/40")
    end

    restart(pid, game)
    reloaded = table(owner, game)
    resource(reloaded, "Lyra", "spell-slot-1", "1/2 disponibles")
    assert has_element?(reloaded, inv, "×1")
    assert has_element?(reloaded, ".combat-player-sheet .card-stats", "HP 6/12")
  end

  for phase <- [:exploration, :combat] do
    test "owner, invited player and DM can inspect every PC in #{phase}", %{owner: owner} do
      guest = player()

      wizard = %{
        Archetypes.wizard(name: "Lía del Río")
        | xp: 310,
          class_features: ["spellcasting"]
      }

      companion = %{
        Archetypes.fighter(name: "Lía-del-Río")
        | hp: 0,
          death_saves: %{successes: 1, fails: 2}
      }

      game =
        game(owner, Archetypes.rogue(), [companion, Dragonex.Monsters.goblin()], {guest, wizard})

      {:ok, w} = World.consume_slot(wizard.name, 1).(Games.load_world(game))
      {:ok, w} = World.apply_condition(wizard.name, "poisoned").(w)
      w = %{w | rest_state: %{wizard.name => %{"hit_dice_used" => 1}}}

      w =
        if unquote(phase) == :combat do
          {:ok, w} = World.begin_combat([wizard.name, "Vex", "goblin", companion.name]).(w)
          {:ok, w} = World.set_current_combatant(wizard.name).(w)
          {:ok, w} = TurnBudget.spend(w, wizard.name, :action)
          w
        else
          w
        end

      paused(game, w, wizard.name)
      player = table(owner, game)
      dm = table(owner, game, "?as=dm")
      own = table(guest, game)
      assert has_element?(own, ".card.mine .level-up")
      assert has_element?(own, ".sheet-details .sheet-weapons")
      refute has_element?(dm, ".level-up")
      refute has_element?(player, ".level-up")

      for {view, rail} <- [
            {player, ".game-rail-right > .sheet"},
            {dm, ".game-rail > .sheet"},
            {player, "#mobile-companions"},
            {dm, "#mobile-companions"}
          ] do
        card = "#{rail} [data-character='#{wizard.name}']"
        detail = card <> " details.sheet-details"
        assert has_element?(view, card <> " .card-sub", "Elfo Mago · nivel 1")
        assert has_element?(view, card <> " .acting-tag", "actuando")
        assert has_element?(view, card <> " .sheet-xp", "310 / 300 XP")
        assert has_element?(view, card <> " .card-stats", "HP 7/7 · CA 12")
        assert has_element?(view, card <> " .cond-badge", "envenenado")
        assert has_element?(view, detail <> "[phx-mounted] > summary", "Ficha completa")
        refute has_element?(view, detail <> "[open]")
        assert has_element?(view, detail <> " [data-resource=hit-dice]", "0/1 · d6")
        assert has_element?(view, detail <> " [data-resource=spell-slot-1]", "1/2 disponibles")
        assert has_element?(view, detail <> " [data-resource=arcane-recovery]", "Disponible")
        assert has_element?(view, detail <> " .inventory-list li", "Grimorio")
        assert has_element?(view, detail <> " .inventory-quantity", "×1")
        assert has_element?(view, detail <> " .sheet-weapons", "Bastón")
        assert has_element?(view, detail <> " .sheet-spells", "Rayo ígneo")
        assert has_element?(view, detail <> " .class-features", "Conjuración")
        assert has_element?(view, detail <> " .abil strong", "16")
        assert has_element?(view, rail <> " .death-pips", "1 éxito · 2 fallos")

        if unquote(phase) == :combat do
          assert has_element?(view, card <> " .econ.is-spent", "Acción")
          assert has_element?(view, card <> " .econ.is-ready", "Reacción")
        else
          refute has_element?(view, card <> " .action-economy")
        end
      end

      for view <- [player, dm, own] do
        ids =
          render(view)
          |> LazyHTML.from_fragment()
          |> LazyHTML.query(".sheet-details")
          |> LazyHTML.attribute("id")

        assert ids != []
        assert ids == Enum.uniq(ids)
        assert Enum.all?(ids, &Regex.match?(~r/^[a-zA-Z0-9_-]+$/, &1))
        refute has_element?(view, ".side-enemy .sheet-details")
      end
    end
  end
end
