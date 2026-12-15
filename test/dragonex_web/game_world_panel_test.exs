defmodule DragonexWeb.GameWorldPanelTest do
  use DragonexWeb.ConnCase, async: false
  @moduletag :capture_log

  import Dragonex.Test.Harness
  alias Dragonex.{Accounts, Archetypes, Game, Games, I18n, Monsters, World, WorldClock}
  alias DragonexWeb.GameLive.{Components, ConditionBadge}
  alias ExAgent.Models.Test

  @scene "A la orilla del río quedan las ruinas de un molino."
  @fact "Un hilo de lana oscura cuelga de una espina junto al sendero."

  defp scene(world) do
    render_component(&Components.scene_strip/1, world: world, interactive: true)
    |> LazyHTML.from_fragment()
  end

  defp contents(html, selector), do: html |> LazyHTML.query(selector) |> LazyHTML.text()

  test "any confirmed world detail reveals the strip without exposing the placeholder or departure reasons" do
    empty = World.new()
    assert Enum.empty?(LazyHTML.query(scene(empty), "#scene-strip"))
    assert contents(scene(%{empty | scene: @scene}), ".scene-full") == @scene

    {:ok, w} = World.add_fact(@fact).(empty)
    assert contents(scene(w), ".scene-count") =~ "1 pista"
    assert contents(scene(w), ".scene-facts") =~ @fact
    refute contents(scene(w), "#scene-strip") =~ empty.scene

    npc = Monsters.goblin(name: "Mira")
    present = %{empty | scene: nil, characters: %{"Mira" => npc}}
    assert contents(scene(present), ".scene-present button[data-insert='Mira']") == "Mira"
    {:ok, absent} = World.leave_scene("Mira", "secreto del DM").(present)
    assert contents(scene(absent), ".scene-absent") =~ "Mira"
    refute contents(scene(absent), "#scene-strip") =~ "secreto"
    assert Enum.empty?(LazyHTML.query(scene(absent), "button"))

    I18n.with_locale(:en, fn ->
      html = scene(%{w | facts: ["Copper key", "A note <img>"]})
      assert contents(html, ".scene-count") =~ "2 clues"
      assert contents(html, ".scene-journal h3") =~ "Clue journal"
      assert contents(html, ".scene-facts li:first-child") == "A note <img>"
      assert Enum.empty?(LazyHTML.query(html, ".scene-facts img"))
    end)
  end

  test "sourced effects count down against the caster's clock and disappear with concentration" do
    lyra = Archetypes.wizard()
    thane = Archetypes.fighter()
    w = World.new(characters: %{"Lyra" => lyra, "Thane" => thane}, elapsed_seconds: 900)
    {:ok, w} = World.bless("Lyra", ["Thane"], 1).(w)
    {:ok, w} = World.apply_condition("Thane", "poisoned", 30).(w)
    w = WorldClock.advance(w, 12)

    for who <- ["Lyra", "Thane"] do
      [bless] = Enum.filter(ConditionBadge.list(w.characters[who], w), &(&1.spell == "bless"))
      assert bless.meta == "Concentración · Bendición · 48 s"
    end

    for {component, args} <- [
          {&Components.detail_sheet/1, [card: w.characters["Thane"]]},
          {&Components.sheet/1, [card: w.characters["Thane"]]},
          {&Components.combatant/1, [name: "Thane"]}
        ] do
      html = render_component(component, [world: w] ++ args) |> LazyHTML.from_fragment()

      assert contents(
               html,
               ".cond-badge[data-condition=blessed][data-effect*='1d4'][data-state*='Lyra']"
             ) == "bendecido"

      assert contents(html, ".cond-badge[tabindex='0'][data-meta='18 s']") == "envenenado"
    end

    {:ok, w} = World.clear_concentration("Lyra").(w)
    assert [%{key: "poisoned"}] = ConditionBadge.list(w.characters["Thane"], w)
    w = WorldClock.advance(w, 18)
    assert ConditionBadge.list(w.characters["Thane"], w) == []
  end

  test "spell sources, marked quarry, stable recovery and rounds use their own timers" do
    pc = Archetypes.wizard()
    foe = Monsters.goblin()
    w = World.new(characters: %{pc.name => pc, foe.name => foe})

    entry = %{
      "condition" => "paralyzed",
      "source" => "hold_person:Lyra",
      "concentration" => "hold person"
    }

    {:ok, w} = World.impose_sourced_conditions("Lyra", "hold person", [{"goblin", entry}]).(w)
    w = WorldClock.advance(w, 6)
    [held] = ConditionBadge.list(w.characters["goblin"], w)
    assert held.state == "Origen · Lyra"
    assert held.meta =~ "54 s"
    assert held.effect =~ "críticos"

    {:ok, w} = World.set_concentration("Lyra", "hunter's mark:goblin").(w)
    {:ok, w} = World.grant_spiritual_weapon("Lyra", "1d8", 3, 2).(w)
    [mark] = ConditionBadge.list(w.characters["goblin"], w)
    assert mark.label == "Marca del cazador" and mark.meta =~ "1 h"
    assert mark.effect =~ "1d6"

    assert Enum.any?(
             ConditionBadge.list(w.characters["Lyra"], w),
             &(&1.state == "Objetivo · goblin")
           )

    assert Enum.any?(ConditionBadge.list(w.characters["Lyra"], w), &(&1.meta == "2 asaltos"))

    stable = %{pc | hp: 0, death_saves: %{successes: 3, fails: 0}}
    w = WorldClock.track(w, pc.name, "stable_recovery", 7200)

    assert [%{key: "unconscious"}, %{key: "prone"}, %{key: "stabilized", meta: "2 h"}] =
             ConditionBadge.list(stable, w)

    assert ConditionBadge.list(%{stable | death_saves: %{successes: 0, fails: 3}}, w) == []
  end

  test "recorded conditions and active states explain their effects in both table languages" do
    conditions = ~w(poisoned prone frightened hidden blinded deafened charmed paralyzed stunned
      unconscious grappled restrained petrified invisible blessed dodging shield_of_faith
      hunters_mark incapacitated exhaustion diseased surprised shielded mage_armor
      faerie_fire spiritual_weapon spirit_guardians)

    pc = %{
      Archetypes.fighter()
      | conditions: conditions,
        raging: true,
        reckless: true,
        inspired: true,
        uncanny_dodge: true,
        temp_hp: 3,
        smite_slot: 2,
        concentrating: "bless",
        wild_shape: %{beast: "wolf"}
    }

    es = ConditionBadge.list(pc, nil)
    en = I18n.with_locale(:en, fn -> ConditionBadge.list(pc, nil) end)
    assert length(es) == length(conditions) + 8

    for {spanish, english} <- Enum.zip(es, en) do
      assert spanish.key == english.key
      refute spanish.effect == english.effect
      refute spanish.effect =~ "El DM determina"
      refute spanish.label =~ "_"
      refute english.label =~ "_"
    end

    assert Enum.any?(en, &(&1.label == "Shield of Faith" and &1.effect =~ "+2 AC"))
    assert Enum.any?(en, &(&1.label == "wolf form"))
    assert Enum.any?(en, &(&1.label == "Divine Smite" and &1.state == "Level 2"))
  end

  test "a marked target loses its hint on expiry even when the record is still present" do
    w = World.new(characters: %{"Lyra" => Archetypes.wizard(), "goblin" => Monsters.goblin()})
    {:ok, w} = World.grant_mage_armor(["Lyra"]).(w)
    {:ok, w} = World.begin_combat(["Lyra", "goblin"]).(WorldClock.advance(w, 6))
    {:ok, w} = World.set_current_combatant("Lyra").(w)
    {:ok, w} = World.mark_guided("goblin", "Lyra").(w)

    assert [%{key: "mage_armor", meta: "7 h 59 min 54 s"}] =
             ConditionBadge.list(w.characters["Lyra"], w)

    assert [%{key: "guided", state: "Origen · Lyra", effect: effect}] =
             ConditionBadge.list(w.characters["goblin"], w)

    assert effect =~ "ventaja"
    {:ok, w} = World.set_current_combatant("goblin").(w)
    {:ok, w} = World.set_current_combatant("Lyra").(%{w | round: w.round + 1})
    assert w.characters["goblin"].conditions != []
    assert ConditionBadge.list(w.characters["goblin"], w) == []
  end

  defp create(roster, locale \\ "es") do
    Dragonex.Test.Sandbox.start_shared!()

    {:ok, user} =
      Accounts.register(%{
        email: "panel-#{Ecto.UUID.generate()}@dragonex.test",
        password: "password123",
        display_name: "Mara"
      })

    conn = build_conn() |> Plug.Test.init_test_session(%{}) |> DragonexWeb.UserAuth.log_in(user)

    {:ok, game} =
      Games.create_game(user_id: user.id, roster: roster, scene: @scene, locale: locale)

    {conn, game, Games.load_world(game)}
  end

  for locale <- ["es", "en"] do
    test "only the active player can add living targets and combat shortcuts in #{locale}" do
      fallen = fn name, successes, fails ->
        {%{
           Archetypes.fighter(name: name)
           | hp: 0,
             death_saves: %{successes: successes, fails: fails}
         }, :ai}
      end

      roster = [
        {Archetypes.fighter(), :human},
        {Archetypes.wizard(), :ai},
        {Monsters.goblin(), :ai},
        {Monsters.goblin(name: "Ada"), :ai},
        fallen.("Vera", 0, 0),
        fallen.("Nia", 0, 2),
        fallen.("Bram", 0, 3),
        fallen.("Ana", 3, 2)
      ]

      {conn, game, w} = create(roster, unquote(locale))
      {:ok, w} = World.leave_scene("Ada", "Tras la puerta").(w)
      {:ok, w} = World.begin_combat(~w(Thane goblin Lyra Vera Nia Bram Ana)).(w)
      {:ok, w} = World.set_current_combatant("Thane").(w)
      {:ok, _} = Games.save_state(game.id, w, "Thane", 1, :paused)
      {:ok, pid} = Game.ensure_started(game.id, model: %Test{})
      {:ok, view, _} = live(conn, "/games/#{game.id}")
      {:ok, dm, _} = live(conn, "/games/#{game.id}?as=dm")
      assert has_element?(view, "#scene-strip .scene-absent", "Ada")
      assert has_element?(view, "#scene-strip button[data-insert=goblin]")

      for selector <- [".initiative .ini-name", ".combat-tracker .ct-target"] do
        for name <- ~w(goblin Lyra),
            do: assert(has_element?(view, selector <> "[data-insert='#{name}']"))

        for name <- ~w(Thane Ada Vera Nia Bram Ana),
            do: refute(has_element?(view, selector <> "[data-insert='#{name}']"))
      end

      choices =
        view |> render() |> LazyHTML.from_fragment() |> LazyHTML.query("#quick-actions button")

      phrases =
        if unquote(locale) == "es",
          do: ["Esquivo los ataques", "Intento estabilizar a Nia"],
          else: ["I take the Dodge action", "I try to stabilize Nia"]

      assert LazyHTML.attribute(choices, "data-insert") == phrases
      refute has_element?(dm, "[data-insert], #quick-actions")
      assert has_element?(dm, ".combatant .cond-badge[data-condition=stabilized]")
      assert Game.world(pid) == w
    end
  end

  test "the live journal, absence and condition change before narration and survive reloading" do
    {conn, game, w} =
      create([{Archetypes.fighter(), :human}, {Monsters.goblin(name: "Mira"), :ai}])

    {:ok, _} = Games.save_state(game.id, w, "dm", 1, :paused)
    parent = self()

    script = [
      tool_calls([call("establish_fact", %{"fact" => @fact})]),
      tool_calls([call("leave_scene", %{"who" => "Mira", "reason" => "Vuelve a su aldea."})]),
      tool_calls([call("apply_condition", %{"target" => "Thane", "condition" => "poisoned"})]),
      fn _, _ ->
        send(parent, {:ready, self()})
        receive do: (:proceed -> narration("El molino queda en silencio."))
      end
    ]

    {:ok, pid} = Game.ensure_started(game.id, model: %Test{script: script})
    {:ok, view, _} = live(conn, "/games/#{game.id}")
    assert has_element?(view, "#scene-strip .scene-present button[data-insert=Mira]")
    assert has_element?(view, "#quick-actions button[data-insert='Hacemos un descanso corto']")
    assert has_element?(view, "#quick-actions button[data-insert='Hacemos un descanso largo']")
    refute has_element?(view, ".scene-count")
    :ok = Game.resume(pid)
    assert_receive {:ready, runner}, 4_000
    {:ok, reload, _} = live(conn, "/games/#{game.id}")

    for table <- [view, reload] do
      assert has_element?(table, "#scene-strip .scene-count", "1 pista")
      assert has_element?(table, ".scene-facts li", @fact)
      assert has_element?(table, ".scene-absent", "Mira")
      refute has_element?(table, "#scene-strip .scene-present")

      assert has_element?(
               table,
               ".cond-badge[data-condition=poisoned][data-effect*='Desventaja']"
             )
    end

    assert Games.load_world(Games.get_game(game.id)).facts == [@fact]
    send(runner, :proceed)
  end

  test "a finished game offers the journal and hints with no draft buttons" do
    {conn, game, w} = create([{Archetypes.fighter(), :human}, {Monsters.goblin(), :ai}])
    {:ok, w} = World.add_fact(@fact).(w)
    {:ok, _} = Games.save_state(game.id, w, "Thane", 1, :ended)
    {:ok, _} = Game.ensure_started(game.id, model: %Test{})
    {:ok, view, _} = live(conn, "/games/#{game.id}")
    assert has_element?(view, "#scene-strip .scene-facts", @fact)
    assert has_element?(view, ".scene-who", "goblin")
    refute has_element?(view, "[data-insert], #quick-actions")
  end
end
