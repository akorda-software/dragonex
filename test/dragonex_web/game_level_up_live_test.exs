defmodule DragonexWeb.GameLevelUpLiveTest do
  use DragonexWeb.ConnCase, async: false
  @moduletag :capture_log

  import Dragonex.Test.Harness
  alias Dragonex.{Accounts, Archetypes, Character, Game, Games, Rest, World}
  alias ExAgent.Models.Test

  setup do
    Dragonex.Test.Sandbox.start_shared!()
    user = user()
    %{conn: login(user), user: user}
  end

  defp user do
    {:ok, user} =
      Accounts.register(%{
        email: "xp-#{Ecto.UUID.generate()}@dragonex.test",
        password: "password123",
        display_name: "Jugador"
      })

    user
  end

  defp login(user, locale \\ "es") do
    build_conn()
    |> Plug.Test.init_test_session(%{"locale" => locale})
    |> DragonexWeb.UserAuth.log_in(user)
  end

  defp library(user, hero), do: user |> Accounts.get_user_hero(hero.id) |> Accounts.hero_sheet()

  defp paused(game, world, actor, script \\ []) do
    {:ok, _} = Games.save_state(game.id, world, actor, world.round, :paused)
    {:ok, pid} = Game.ensure_started(game.id, model: %Test{script: script})
    pid
  end

  defp grant(who, amount) do
    [
      tool_calls([call("grant_xp", %{"who" => who, "amount" => amount})]),
      narration("El sendero queda libre al fin. ¿Qué camino tomas?")
    ]
  end

  defp finish_grant(pid, name) do
    assert :ok = Game.resume(pid)
    assert :ok = Game.await(pid, &(&1.current == name and &1.status == :waiting))
    assert :ok = Game.pause(pid)
  end

  test "an earned level opens the linked hero, syncs only XP and returns to the live sheet",
       %{conn: conn, user: user} do
    pc =
      Character.new(
        name: "Mara",
        class: "paladin",
        hp: 12,
        max_hp: 12,
        con: 14,
        cha: 16,
        lay_on_hands_pool: 5,
        divine_sense_uses: 4
      )

    {:ok, hero} = Accounts.save_hero(user, pc)
    {:ok, game} = Games.create_game(user_id: user.id, roster: [{pc, :human, hero.id}])
    {:ok, w} = World.grant_xp("Mara", 150).(Games.load_world(game))
    {:ok, w} = World.apply_damage("Mara", 5).(w)
    {:ok, w} = World.grant_item("Mara", "Llave de cobre", 1).(w)
    w = put_in(w.characters["Mara"].lay_on_hands_pool, 1)
    w = %{w | rest_state: %{"Mara" => %{"hit_dice_used" => 1}}, scene_refresh_pending: false}
    pid = paused(game, w, "dm", grant("Mara", 245))
    path = "/games/#{game.id}"
    editor = "/heroes/#{hero.id}/level-up?game_id=#{game.id}"
    {:ok, table, _} = live(conn, path)
    assert has_element?(table, ".game-rail-left .sheet-xp", "150 / 300 XP")
    assert has_element?(table, ".sheet-xp progress[max='300'][value='150']")
    refute has_element?(table, ".level-up")

    finish_grant(pid, "Mara")
    assert has_element?(table, ".game-rail-left .level-up[href='#{editor}']", "Subir a nivel 2")
    assert has_element?(table, ".mobile-player-sheet a.level-up[href='#{editor}']")
    assert has_element?(table, "#sheet-drawer", "Subir a nivel 2")
    assert library(user, hero).xp == 0
    result = table |> element(".game-rail-left .level-up") |> render_click()
    {:ok, view, _} = follow_redirect(result, conn, editor)
    assert has_element?(view, "a.nav-link[href='#{path}']", "← volver a la partida")
    assert has_element?(view, ".form-actions a[href='#{path}']", "Cancelar")
    assert has_element?(view, "[data-resource=xp]", "395 / 300 XP")
    assert has_element?(view, ".auto", "Conjuración")
    assert library(user, hero) == %{pc | xp: 395}

    # A second open table must also refresh, independently of navigation.
    {:ok, watching, _} = live(conn, path)
    result = view |> element("button[phx-click=confirm]") |> render_click()
    {:ok, returned, _} = follow_redirect(result, conn, path)

    for v <- [returned, watching] do
      assert has_element?(v, ".game-rail-left .card-sub", "nivel 2")
      assert has_element?(v, ".card-stats", "HP 7/20")
      assert has_element?(v, ".sheet-xp", "395 / 900 XP")
      assert has_element?(v, "[data-resource=hit-dice]", "1/2 · d10")
      assert has_element?(v, "[data-resource=spell-slot-1]", "2/2 disponibles")
      assert has_element?(v, "[data-resource=lay_on_hands_pool]", "6/10 disponibles")
      assert has_element?(v, ".class-features", "Conjuración")
      assert has_element?(v, ".inventory-list", "Llave de cobre")
      refute has_element?(v, ".level-up")
    end

    assert %{level: 2, xp: 395, hp: 12, inventory: []} = library(user, hero)
    saved = Game.world(pid)
    assert saved.characters["Mara"].xp == 395
    assert saved == Games.load_world(Games.get_game(game.id))
    assert {:ok, reopened} = Game.restart(game.id, model: %Test{})
    assert Game.world(reopened) == saved
    assert Game.status(reopened) == :paused
  end

  test "cancel returns to the game, and confirmation rechecks XP earned during the choices",
       %{conn: conn, user: user} do
    pc = %{Archetypes.fighter() | xp: 300}
    {:ok, hero} = Accounts.save_hero(user, pc)
    {:ok, game} = Games.create_game(user_id: user.id, roster: [{pc, :human, hero.id}])
    pid = paused(game, Games.load_world(game), "dm", grant(pc.name, 275))
    path = "/games/#{game.id}"
    editor = "/heroes/#{hero.id}/level-up?game_id=#{game.id}"
    {:ok, cancel, _} = live(conn, editor)
    result = cancel |> element(".form-actions a") |> render_click()
    assert {:ok, _, _} = follow_redirect(result, conn, path)
    assert library(user, hero) == pc
    {:ok, view, _} = live(conn, editor)
    {:ok, stale, _} = live(conn, editor)
    finish_grant(pid, pc.name)
    render_click(view, "confirm")
    assert_redirect(view, path)
    assert %{level: 2, xp: 575} = library(user, hero)
    assert Game.world(pid).characters[pc.name].xp == 575
    render_click(stale, "confirm")
    assert %{"info" => _} = assert_redirect(stale, path)
    assert Game.world(pid).characters[pc.name].level == 2
  end

  test "opening a dormant game keeps the higher XP total without starting the loop",
       %{user: user} do
    pc = Archetypes.wizard()
    {:ok, hero} = Accounts.save_hero(user, pc)

    {:ok, game} =
      Games.create_game(user_id: user.id, roster: [{%{pc | xp: 445}, :human, hero.id}])

    editor = "/heroes/#{hero.id}/level-up?game_id=#{game.id}"
    conn = login(user, "en")
    {:ok, view, _} = live(conn, editor)
    assert has_element?(view, "a.nav-link[href='/games/#{game.id}']", "← back to the game")
    assert has_element?(view, "[data-resource=xp]", "445 / 300 XP")
    assert library(user, hero) == %{pc | xp: 445}
    view |> element("a.nav-link") |> render_click()
    assert_redirect(view, "/games/#{game.id}")

    {:ok, _} = Accounts.grant_xp(user, hero.id, 100)
    {:ok, reopened, _} = live(conn, editor)
    assert has_element?(reopened, "[data-resource=xp]", "545 / 300 XP")
    assert library(user, hero) == %{pc | xp: 545}
    assert Games.load_world(Games.get_game(game.id)).characters[pc.name].xp == 445
    refute Game.Supervisor.whereis(game.id)
  end

  test "a failed game sync is visible on return and does not undo the library level",
       %{conn: conn, user: user} do
    pc = %{Archetypes.fighter() | xp: 340}
    {:ok, hero} = Accounts.save_hero(user, pc)
    {:ok, game} = Games.create_game(user_id: user.id, roster: [{pc, :human, hero.id}])
    world = Games.load_world(game)
    pid = paused(game, world, pc.name)
    {:ok, view, _} = live(conn, "/heroes/#{hero.id}/level-up?game_id=#{game.id}")

    Ecto.Adapters.SQL.query!(
      Dragonex.Repo,
      "ALTER TABLE games ADD CONSTRAINT reject_game_progression CHECK (id <> #{game.id} OR world #>> '{characters,Thane,level}' = '1')",
      []
    )

    result = render_click(view, "confirm")
    {:ok, back, _} = follow_redirect(result, conn, "/games/#{game.id}")

    assert has_element?(
             back,
             "#app-flash-error[role=alert]",
             "no se pudo actualizar esta partida"
           )

    assert library(user, hero).level == 2
    assert Game.world(pid) == world
    assert Games.load_world(Games.get_game(game.id)) == world
  end

  test "a guest levels up in combat with ASI, keeping the turn and the spent resources",
       %{user: owner} do
    guest = user()

    pc =
      Character.new(
        name: "Aro",
        class: "paladin",
        level: 3,
        xp: 900,
        con: 12,
        cha: 13,
        hp: 24,
        max_hp: 24,
        lay_on_hands_pool: 15,
        divine_sense_uses: 2
      )

    {:ok, hero} = Accounts.save_hero(guest, pc)

    {:ok, lobby} =
      Games.create_game(
        user_id: owner.id,
        open_slots: 1,
        roster: [{Archetypes.rogue(), :human}, {Dragonex.Monsters.goblin(), :ai}]
      )

    {:ok, game} = Games.join_game(lobby, guest, pc, hero_id: hero.id)
    w = Games.load_world(game)
    assert w.spell_slots["Aro"] == %{1 => 3}
    {:ok, w} = World.grant_xp("Aro", 1900).(w)
    {:ok, w} = World.apply_damage("Aro", 9).(w)
    {:ok, w} = World.consume_slot("Aro", 1).(w)
    {:ok, w} = World.spend_divine_sense("Aro").(w)
    {:ok, w} = World.begin_combat(["Vex", "Aro", "goblin"]).(w)
    {:ok, w} = World.set_current_combatant("Vex").(w)
    {:ok, w} = Dragonex.TurnBudget.spend(w, "Vex", :action)
    pid = paused(game, w, "Vex")
    conn = login(guest)
    path = "/games/#{game.id}"
    {:ok, table, _} = live(conn, path)
    assert {:error, :not_found} = Accounts.sync_hero_game_xp(owner, hero.id, game.id)
    assert library(guest, hero).xp == 900
    result = table |> element(".combat-player-sheet .level-up") |> render_click()

    {:ok, upgrade, _} =
      follow_redirect(result, conn, "/heroes/#{hero.id}/level-up?game_id=#{game.id}")

    for ability <- ["con", "cha"] do
      render_click(upgrade, "asi_adjust", %{"ability" => ability, "delta" => "1"})
    end

    result = render_click(upgrade, "confirm")
    {:ok, returned, _} = follow_redirect(result, conn, path)
    assert has_element?(returned, ".combat-player-sheet .card-sub", "nivel 4")
    assert has_element?(returned, ".combat-player-sheet .abil strong", "14")
    assert has_element?(returned, "[data-resource=divine_sense_uses]", "2/3 disponibles")
    assert has_element?(returned, "[data-resource=spell-slot-1]", "2/3 disponibles")
    after_world = Game.world(pid)
    assert %{xp: 2800, level: 4, hp: 15, con: 13, cha: 14} = after_world.characters["Aro"]
    assert after_world.turn_state == w.turn_state
    assert after_world.current_combatant == "Vex"
    assert after_world == Games.load_world(Games.get_game(game.id))
  end

  test "invalid, foreign or mismatched origins never import XP or supply a return link",
       %{conn: conn, user: owner} do
    pc = Archetypes.wizard()
    {:ok, hero} = Accounts.save_hero(owner, pc)
    rich = %{pc | xp: 3210}
    {:ok, other} = Games.create_game(user_id: user().id, roster: [{rich, :human, hero.id}])
    {:ok, different} = Games.create_game(user_id: owner.id, roster: [{rich, :human}])

    {:ok, companion} =
      Games.create_game(
        user_id: owner.id,
        roster: [{Archetypes.fighter(), :human}, {rich, :ai, hero.id}]
      )

    for id <- [
          other.id,
          different.id,
          companion.id,
          "oops",
          "-1",
          "9223372036854775808",
          "%2F%2Fexample.org"
        ] do
      {:ok, view, html} = live(conn, "/heroes/#{hero.id}/level-up?game_id=#{id}")
      assert has_element?(view, "a.nav-link[href='/heroes/#{hero.id}']")
      assert has_element?(view, ".form-actions a[href='/heroes/#{hero.id}']")
      refute has_element?(view, "[data-resource=xp]")
      refute html =~ "3210 XP"
      assert library(owner, hero) == pc
    end

    refute Game.Supervisor.whereis(other.id)
  end

  test "a preset advances from its own sheet once per displayed level, even with excess XP",
       %{conn: conn, user: user} do
    pc = %{Archetypes.fighter() | xp: 1000, hp: 6, second_wind_used: true}
    ally = %{Archetypes.wizard() | xp: 1200}
    {:ok, game} = Games.create_game(user_id: user.id, roster: [{pc, :human}, {ally, :ai}])
    w = %{Games.load_world(game) | rest_state: %{pc.name => %{"hit_dice_used" => 1}}}
    pid = paused(game, w, pc.name)
    path = "/games/#{game.id}"
    {:ok, view, _} = live(conn, path)
    refute has_element?(view, "a.level-up")
    refute has_element?(view, "#mobile-companions .level-up")
    assert {:error, :forbidden} = Game.level_up_preset(pid, user, ally.name, 1)
    assert {:error, :forbidden} = Game.level_up_preset(pid, user(), pc.name, 1)
    {:ok, dm, _} = live(conn, path <> "?as=dm")
    refute has_element?(dm, ".level-up")
    render_click(dm, "level_up_preset", %{"level" => "1", "viewer" => pc.name})
    assert Game.world(pid) == w
    view |> element(".mobile-player-sheet button.level-up") |> render_click()
    assert has_element?(view, ".game-rail-left .card-sub", "nivel 2")
    assert has_element?(view, ".card-stats", "HP 6/")
    assert has_element?(view, "[data-resource=second-wind]", "Gastado")
    assert has_element?(view, ".class-features", "Oleada de acción")
    assert has_element?(view, ".sheet-xp", "1000 / 900 XP")
    assert has_element?(view, ".mobile-player-sheet button.level-up", "Subir a nivel 3")
    updated = Game.world(pid)
    assert updated.characters[ally.name] == ally
    assert Rest.remaining(updated, pc.name) == 1
    assert {:error, :stale_level} = Game.level_up_preset(pid, user, pc.name, 1)
    render_click(view, "level_up_preset", %{"level" => "1"})
    assert Game.world(pid) == updated
    assert Games.load_world(Games.get_game(game.id)) == updated
    {:ok, reopened} = Game.restart(game.id, model: %Test{})
    assert Game.world(reopened) == updated
    assert Accounts.list_heroes(user) == []
  end

  test "a forged click cannot bypass the threshold, the hero editor or level 20",
       %{user: user} do
    pc = Archetypes.fighter()
    {:ok, hero} = Accounts.save_hero(user, pc)

    for {xp, level, hero_id, reason} <- [
          {299, 1, nil, :insufficient_xp},
          {400, 1, hero.id, :forbidden},
          {378_000, 20, nil, :insufficient_xp}
        ] do
      sheet = %{pc | xp: xp, level: level}

      {:ok, game} =
        Games.create_game(user_id: user.id, locale: "en", roster: [{sheet, :human, hero_id}])

      before = Games.load_world(game)
      pid = paused(game, before, pc.name)
      {:ok, view, _} = live(login(user, "en"), "/games/#{game.id}")
      refute has_element?(view, "button.level-up")
      if level == 20, do: assert(has_element?(view, ".sheet-xp", "378000 XP · Maximum level"))
      if hero_id, do: assert(has_element?(view, "a.level-up", "Level up to 2"))
      render_click(view, "level_up_preset", %{"level" => to_string(level)})
      assert {:error, ^reason} = Game.level_up_preset(pid, user, pc.name, level)
      assert Game.world(pid) == before
      assert Games.load_world(Games.get_game(game.id)) == before
    end
  end
end
