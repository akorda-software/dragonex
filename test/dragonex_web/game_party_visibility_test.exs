defmodule DragonexWeb.GamePartyVisibilityTest do
  use DragonexWeb.ConnCase, async: false
  @moduletag :capture_log

  alias Dragonex.{Accounts, Archetypes, Character, Game, Games, World}
  import Dragonex.Test.Harness

  setup do
    Dragonex.Test.Sandbox.start_shared!()

    {:ok, user} =
      Accounts.register(%{
        email: "party-#{Ecto.UUID.generate()}@dragonex.test",
        password: "password123",
        display_name: "Grupo"
      })

    conn = build_conn() |> Plug.Test.init_test_session(%{}) |> DragonexWeb.UserAuth.log_in(user)
    %{conn: conn, user: user}
  end

  test "exploration shows all six PCs and places the viewer first", %{conn: conn, user: user} do
    pcs = party()
    {view, _game} = table(conn, user, pcs)

    for pc <- pcs do
      assert has_element?(view, ".game-rail .sheet .card-name", pc.name)
    end

    assert has_element?(view, ".game-rail-left > .sheet:first-child .card.mine", "Zuria")
    assert length(nodes(view, ".game-rail > .sheet .card-name")) == 6
  end

  for phase <- [:exploration, :combat] do
    test "mobile companions expose all other PCs including a fallen one in #{phase}", %{
      conn: conn,
      user: user
    } do
      [first | rest] = party()
      first = %{first | hp: 0, death_saves: %{successes: 1, fails: 1}}
      pcs = [first | rest]
      {view, _game} = table(conn, user, pcs, phase: unquote(phase))

      assert has_element?(view, "#mobile-companions summary", "Compañeros (5)")

      for pc <- Enum.drop(pcs, -1) do
        assert has_element?(view, "#mobile-companions .card-name", pc.name)
      end

      refute has_element?(view, "#mobile-companions .card-name", "Zuria")
      assert has_element?(view, "#mobile-companions .is-down", "Caído")
      assert has_element?(view, "#mobile-companions .card-stats", "HP 0/12")
    end
  end

  test "an absent NPC is removed from scene sheets and returns with stored HP", %{
    conn: conn,
    user: user
  } do
    pcs = [List.last(party())]
    npc = Character.new(name: "A retirado", side: "npc", hp: 3, max_hp: 12)
    {view, game} = table(conn, user, pcs, extra: [npc], absent: npc.name)
    refute has_element?(view, ".game-rail .card-name", npc.name)
    assert Games.load_world(Games.get_game(game.id)).characters[npc.name].hp == 3

    {returned, _game} = table(conn, user, pcs, extra: [npc])
    assert has_element?(returned, ".game-rail .card-name", npc.name)
    assert has_element?(returned, ".game-rail .card.side-npc", "HP 3/12")
  end

  test "scene NPCs do not displace PCs and supplemental sheets stay bounded", %{
    conn: conn,
    user: user
  } do
    pcs = party()

    extras =
      for i <- 1..10, do: Character.new(name: "A visitante #{i}", side: "npc", hp: 5, max_hp: 5)

    {view, _game} = table(conn, user, pcs, extra: extras)

    for pc <- pcs do
      assert has_element?(view, ".game-rail > .sheet .card-name", pc.name)
    end

    assert length(nodes(view, ".game-rail > .sheet .card.side-pc")) == 6
    assert length(nodes(view, ".game-rail > .sheet .card.side-npc")) == 2
  end

  test "creator DM inspection can consult the full group on mobile", %{conn: conn, user: user} do
    pcs = party()
    {_view, game} = table(conn, user, pcs)
    {:ok, dm, _} = live(conn, "/games/#{game.id}?as=dm")

    assert has_element?(dm, "#mobile-companions summary", "Grupo (6)")
    assert length(nodes(dm, "#mobile-companions .card-name")) == 6
    refute has_element?(dm, ".card.mine")
  end

  test "a real DM attack updates a companion's HP in the mobile group", %{conn: conn, user: user} do
    pcs = party()
    goblin = Dragonex.Monsters.goblin()

    model = %ExAgent.Models.Test{
      script: [
        tool_calls([
          call("make_attack", %{
            "attacker" => goblin.name,
            "target" => "Aina",
            "weapon" => "scimitar"
          })
        ]),
        narration("El goblin alcanza a Aina.")
      ]
    }

    {view, game} =
      table(conn, user, pcs,
        phase: :combat,
        extra: [goblin],
        initiative: [goblin.name, "Zuria" | Enum.map(Enum.drop(pcs, -1), & &1.name)],
        current: "dm",
        combatant: goblin.name,
        model: model,
        roller: fn sides -> if sides == 20, do: 20, else: 1 end
      )

    assert has_element?(view, "#mobile-companions .card-stats", "HP 12/12")
    pid = Dragonex.Game.Supervisor.whereis(game.id)
    assert :ok = Game.resume(pid)
    assert :ok = Game.await_turn(pid, "Zuria")
    assert Game.world(pid).characters["Aina"].hp == 8
    assert has_element?(view, "#mobile-companions .card-stats", "HP 8/12")
    assert Games.load_world(Games.get_game(game.id)).characters["Aina"].hp == 8
  end

  test "the initiative strip marks sides, HP and the fallen for the mobile table",
       %{conn: conn, user: user} do
    pcs = party()
    goblin = %{Dragonex.Monsters.goblin() | hp: 0}

    {view, _game} =
      table(conn, user, pcs,
        phase: :combat,
        extra: [goblin],
        initiative: ["Zuria", goblin.name | Enum.map(Enum.drop(pcs, -1), & &1.name)]
      )

    assert has_element?(view, ".initiative li.active.side-pc", "Zuria")
    assert has_element?(view, ".initiative li.side-enemy.is-down", goblin.name)
    assert has_element?(view, ".initiative li[title*='HP 12/12'] .ini-hp.hp-high span")
    assert has_element?(view, ".game-rail-right .mobile-combat-tracker", goblin.name)
  end

  test "a downed companion's death saves read from the tracker and the cards",
       %{conn: conn, user: user} do
    [aina | rest] = party()
    pcs = [%{aina | hp: 0, death_saves: %{successes: 1, fails: 2}} | rest]

    {view, _game} = table(conn, user, pcs, phase: :combat)

    saves = "Salvaciones de muerte: 1 éxito · 2 fallos"
    assert has_element?(view, ".combat-tracker .death-pips", saves)
    assert has_element?(view, "#mobile-companions .death-pips", saves)
    assert [_, _] = nodes(view, ".mobile-combat-tracker .death-pips .pips-fail i.on")
  end

  test "the scene strip says where the party is, for how long and who else is there",
       %{conn: conn, user: user} do
    goblin = %{Dragonex.Monsters.goblin() | hp: 0}
    scene = "El cruce del molino, con la noria chapoteando en la acequia."

    {view, _game} =
      table(conn, user, party(), extra: [goblin], world: [scene: scene, elapsed_seconds: 41_535])

    assert has_element?(view, "#scene-strip .scene-full", scene)
    assert has_element?(view, "#scene-strip .scene-clock", "11 h 32 min")
    assert has_element?(view, "#scene-strip .scene-who.side-enemy.is-down", goblin.name)
    refute has_element?(view, "#scene-strip .scene-who", "Aina")
  end

  test "the default placeholder scene shows no strip", %{conn: conn, user: user} do
    {view, _game} = table(conn, user, party(), world: [scene: %World{}.scene])
    refute has_element?(view, "#scene-strip")
  end

  test "a player's own sheet stands alone on the left and every companion on the right",
       %{conn: conn, user: user} do
    {view, _game} = table(conn, user, party())

    assert [_] = nodes(view, ".game-rail-left .card")
    assert has_element?(view, ".game-rail-left .card.detail", "Zuria")

    for name <- ~w(Aina Bran Cira Dara Eira),
        do: assert(has_element?(view, ".game-rail-right > .sheet .card-name", name))
  end

  test "exploration shows all living enemies (not capped at 2) with clickable targets",
       %{conn: conn, user: user} do
    pcs = Enum.take(party(), 2)

    enemies = [
      %{Dragonex.Monsters.goblin() | name: "Diana 1", hp: 30, max_hp: 30},
      %{Dragonex.Monsters.goblin() | name: "Diana 2", hp: 30, max_hp: 30},
      %{Dragonex.Monsters.goblin() | name: "Diana 3", hp: 30, max_hp: 30}
    ]

    {view, _game} = table(conn, user, pcs, extra: enemies)

    assert has_element?(view, ".party-heading-enemies", "Enemigos (3)")
    assert length(nodes(view, ".game-rail-right > .sheet .card.side-enemy")) == 3

    for enemy <- enemies do
      assert has_element?(view, ".game-rail-right > .sheet .card-name", enemy.name)
      assert has_element?(view, ".game-rail-right > .sheet button[data-insert='#{enemy.name}']")
      assert has_element?(view, "#mobile-enemies .card-name", enemy.name)
    end
  end

  test "combat tracker and initiative strip show rolled initiative scores, counts and round progress",
       %{conn: conn, user: user} do
    pcs = Enum.take(party(), 2)
    g1 = %{Dragonex.Monsters.goblin() | name: "Goblin 1", hp: 7, max_hp: 7}
    g2 = %{Dragonex.Monsters.goblin() | name: "Goblin 2", hp: 7, max_hp: 7}
    g3 = %{Dragonex.Monsters.goblin() | name: "Goblin 3", hp: 0, max_hp: 7}

    scores = %{"Bran" => 19, "Goblin 1" => 15, "Aina" => 11, "Goblin 2" => 8}
    order = ["Bran", "Goblin 1", "Aina", "Goblin 2", "Goblin 3"]

    {view, game} =
      table(conn, user, pcs,
        phase: :combat,
        extra: [g1, g2, g3],
        initiative: order,
        initiative_scores: scores,
        acted: ["Bran"],
        combatant: "Goblin 1",
        current: "dm"
      )

    # Persisted cleanly through Codec.
    assert Games.load_world(Games.get_game(game.id)).initiative_scores == scores

    # Summary shows living allies vs living enemies (Goblin 3 is downed at 0 HP).
    assert has_element?(view, ".ct-summary .ct-count-allies", "2 aliados")
    assert has_element?(view, ".ct-summary .ct-count-enemies", "2 enemigos")

    # Initiative scores shown in both top strip and left combat tracker; missing score falls back to #rank.
    assert has_element?(
             view,
             ".combat-tracker .combatant[data-combatant='Bran'][data-initiative='19'] .ct-init",
             "19"
           )

    assert has_element?(
             view,
             ".combat-tracker .combatant[data-combatant='Goblin 1'].acting .ct-init",
             "15"
           )

    assert has_element?(
             view,
             ".combat-tracker .combatant[data-combatant='Goblin 3'][data-initiative='#5'] .ct-init.is-rank",
             "#5"
           )

    assert has_element?(view, ".initiative li.has-acted .ini-score", "19")

    assert has_element?(
             view,
             ".combat-tracker .combatant[data-combatant='Bran'].has-acted .ct-acted",
             "✓"
           )
  end

  defp party do
    for name <- ["Aina", "Bran", "Cira", "Dara", "Eira", "Zuria"],
        do: %{Archetypes.fighter() | name: name}
  end

  defp table(conn, user, pcs, opts \\ []) do
    viewer = List.last(pcs)
    others = Enum.drop(pcs, -1) ++ Keyword.get(opts, :extra, [])
    roster = [{viewer, :human} | Enum.map(others, &{&1, :ai})]

    {:ok, game} = Games.create_game(title: "El grupo completo", user_id: user.id, roster: roster)
    world = game |> Games.load_world() |> Map.merge(Map.new(Keyword.get(opts, :world, [])))

    world =
      if name = opts[:absent] do
        {:ok, absent} = World.leave_scene(name, "Se retira de la posada").(world)
        absent
      else
        world
      end

    world =
      if opts[:phase] == :combat do
        order = Keyword.get(opts, :initiative, Enum.map(pcs, & &1.name))
        scores = Keyword.get(opts, :initiative_scores, %{})
        {:ok, combat} = World.begin_combat(order, [], scores).(world)
        {:ok, combat} = World.set_current_combatant(opts[:combatant] || viewer.name).(combat)

        case opts[:acted] do
          names when is_list(names) ->
            %{combat | acted_this_round: MapSet.union(combat.acted_this_round, MapSet.new(names))}

          _ ->
            combat
        end
      else
        world
      end

    {:ok, game} = Games.save_state(game.id, world, opts[:current] || viewer.name, 1, :paused)

    game_opts =
      Keyword.take(opts, [:roller]) |> Keyword.put(:model, opts[:model] || %ExAgent.Models.Test{})

    Dragonex.Test.GameFixture.start!({Game, {game.id, game_opts}})
    {:ok, view, _} = live(conn, "/games/#{game.id}")
    {view, game}
  end

  defp nodes(view, selector),
    do: view |> render() |> LazyHTML.from_fragment() |> LazyHTML.query(selector) |> Enum.to_list()
end
