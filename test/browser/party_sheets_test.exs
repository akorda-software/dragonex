defmodule DragonexWeb.Browser.PartySheetsTest do
  use ExUnit.Case, async: false
  @moduletag browser: true, capture_log: true, timeout: 60_000

  import Dragonex.Test.Harness
  alias Dragonex.{Accounts, Archetypes, Game, Games, Item, Monsters, World, WorldClock}
  alias Dragonex.Heroes.Spells
  alias ExAgent.Models.Test

  setup do
    Dragonex.Test.Sandbox.start_shared!()
    python = System.find_executable("python3") || flunk("Install Python Playwright and Chromium")

    http =
      start_supervised!(
        {Bandit, plug: DragonexWeb.Endpoint, ip: {127, 0, 0, 1}, port: 0, startup_log: false}
      )

    {:ok, {{127, 0, 0, 1}, port}} = ThousandIsland.listener_info(http)
    password = Ecto.UUID.generate()

    {:ok, user} =
      Accounts.register(%{
        email: "sheets-#{Ecto.UUID.generate()}@dragonex.test",
        password: password,
        display_name: "Mara"
      })

    %{python: python, port: port, user: user, password: password}
  end

  defp browse(context, game, script, args \\ []) do
    {output, status} =
      System.cmd(context.python, [Path.join(__DIR__, script) | args],
        env: [
          {"TABLE_URL", "http://localhost:#{context.port}/games/#{game.id}"},
          {"TEST_EMAIL", context.user.email},
          {"TEST_PASSWORD", context.password}
        ],
        stderr_to_stdout: true
      )

    assert status == 0, output
  end

  test "an expanded companion keeps its place across live updates and a change of rail",
       context do
    # Lyra is in the left rail for the exploring DM and on the right in combat.
    others = for name <- ~w(Aina Bran Nerea Zara), do: {Archetypes.fighter(name: name), :ai}

    # Equal rolls put the human first, so the script ends at a real input prompt.
    roster = [
      {%{Archetypes.fighter() | dex: 18}, :human},
      {Archetypes.wizard(), :ai},
      {Monsters.goblin(), :ai} | others
    ]

    {:ok, game} = Games.create_game(user_id: context.user.id, roster: roster, locale: "es")
    {:ok, world} = World.consume_slot("Lyra", 1).(Games.load_world(game))
    {:ok, _} = Games.save_state(game.id, world, "dm", world.round, :paused)

    script = [
      tool_calls([
        call("grant_item", %{
          "who" => "Lyra",
          "item" => "Llave de cobre",
          "quantity" => 2,
          "source" => "cofre"
        })
      ]),
      tool_calls([call("arcane_recovery", %{"who" => "Lyra"})]),
      tool_calls([call("grant_xp", %{"who" => "Lyra", "amount" => 150})]),
      tool_calls([call("roll_initiative", %{"surprised" => []})]),
      narration("El goblin se asoma tras los sacos de harina.")
    ]

    {:ok, pid} = Game.ensure_started(game.id, model: %Test{script: script}, roller: fn _ -> 2 end)

    browse(context, game, "party_sheets.py")
    assert :ok = Game.await_turn(pid, "Thane")
    assert Game.world(pid).phase == :combat
    assert Game.world(pid).characters["Lyra"].arcane_recovery_used
    assert Games.load_world(Games.get_game(game.id)) == Game.world(pid)
  end

  test "hover, keyboard and touch inspect sheets and insert drafts without declaring", context do
    lyra = Archetypes.wizard()
    light = Spells.to_character_spell(Spells.get("dancing lights"), :int)

    inventory = [
      %Item{kind: :gear, name: "Potion of Healing", qty: 2},
      %Item{kind: :gear, name: "Llave de cobre", qty: 1} | lyra.inventory
    ]

    lyra = %{
      lyra
      | hp: 4,
        xp: 190,
        spells: [light | lyra.spells],
        inventory: inventory,
        race: "dragonborn",
        breath_weapon_used: true
    }

    thane = %{Archetypes.fighter() | second_wind_used: true, level: 2, hp: 14, max_hp: 20}

    {:ok, game} =
      Games.create_game(
        user_id: context.user.id,
        roster: [{lyra, :human}, {thane, :ai}, {Archetypes.rogue(), :ai}],
        scene: "El río pasa bajo las aspas quietas de un molino.",
        locale: "es",
        title: "El paso de la luna"
      )

    {:ok, _} =
      Games.append_event(game.id, :narration, "dm", "all", %{
        text:
          "La puerta del molino se abre con el viento. Al otro lado, una cuerda tensa cruza el suelo y se pierde bajo los sacos de harina."
      })

    {:ok, _} = Games.save_state(game.id, Games.load_world(game), lyra.name, 1, :waiting)
    {:ok, pid} = Game.ensure_started(game.id, model: %Test{})
    assert :ok = Game.await_turn(pid, lyra.name)
    world = Game.world(pid)
    events = Games.count_events(game.id)
    browse(context, game, "sheet_chips.py")
    assert Game.status(pid) == :waiting
    assert Game.world(pid) == world
    assert Games.count_events(game.id) == events
  end

  @scene "La rueda del molino se ha detenido. Una luz azul se filtra bajo la puerta del almacén."
  @clue "La harina del umbral conserva una sola hilera de huellas."

  test "the open journal and card feedback follow real commits across initiative", context do
    roster = [
      {%{Archetypes.fighter() | dex: 18}, :human},
      {%{Archetypes.wizard() | hp: 2}, :ai},
      {Archetypes.rogue(), :ai},
      {%{Monsters.goblin() | dex: 20}, :ai},
      {%{Monsters.bandit(name: "Mira") | side: "ally"}, :ai},
      {%{Monsters.bandit(name: "Leo") | side: "ally"}, :ai}
    ]

    {:ok, game} =
      Games.create_game(user_id: context.user.id, roster: roster, locale: "es", scene: @scene)

    {:ok, w} =
      World.add_fact("Mira vio una barca sin remos junto al embarcadero.").(
        Games.load_world(game)
      )

    {:ok, w} = World.add_fact("La llave de cobre lleva grabada una luna.").(w)
    {:ok, w} = World.leave_scene("Leo", "Se ha marchado a la aldea.").(w)
    {:ok, _} = Games.save_state(game.id, %{w | elapsed_seconds: 4200}, "dm", 1, :paused)

    {:ok, _} =
      Games.append_event(game.id, :narration, "dm", "all", %{
        text:
          "Mira se aparta de la puerta. Bajo el ruido del agua se oye un golpe seco, después otro."
      })

    # Use three different characters so a single patch can carry all three changes.
    script = [
      tool_calls([call("establish_fact", %{"fact" => @clue})]),
      tool_calls([
        call("leave_scene", %{"who" => "Mira", "reason" => "Corre en busca de ayuda."})
      ]),
      tool_calls([
        call("grant_item", %{
          "who" => "Vex",
          "item" => "Llave de cobre",
          "quantity" => 1,
          "source" => "cofre"
        })
      ]),
      tool_calls([call("heal", %{"target" => "Lyra", "dice" => "1d4+1"})]),
      tool_calls([call("roll_initiative", %{"surprised" => []})]),
      narration("El goblin sale del almacén y Mira corre hacia la aldea."),
      tool_calls([
        call("make_attack", %{"attacker" => "goblin", "target" => "Thane", "weapon" => "scimitar"})
      ]),
      narration("El goblin alcanza a Thane.")
    ]

    roller = fn sides -> if sides == 20, do: 18, else: 2 end
    {:ok, pid} = Game.ensure_started(game.id, model: %Test{script: script}, roller: roller)
    browse(context, game, "world_panel.py", ["exploration"])
    assert :ok = Game.await_turn(pid, "Thane")
    world = Game.world(pid)
    assert world.phase == :combat and @clue in world.facts
    assert world.characters["Thane"].hp == 5
    assert world.characters["Lyra"].hp == 5
    assert Games.load_world(Games.get_game(game.id)) == world
  end

  test "a weapon and living target complete one editable draft on desktop and touch", context do
    thane = %{Archetypes.fighter() | hp: 9, xp: 230}
    down = %{Archetypes.rogue() | hp: 0, death_saves: %{successes: 1, fails: 2}}
    roster = [{thane, :human}, {Archetypes.wizard(), :ai}, {down, :ai}, {Monsters.goblin(), :ai}]

    {:ok, game} =
      Games.create_game(user_id: context.user.id, roster: roster, locale: "es", scene: @scene)

    {:ok, w} = World.add_fact(@clue).(Games.load_world(game))
    {:ok, w} = World.bless("Lyra", ["Thane"], 1).(w)
    {:ok, w} = World.apply_condition("goblin", "prone").(w)
    {:ok, w} = World.begin_combat(~w(Thane goblin Lyra Vex)).(WorldClock.advance(w, 12))
    {:ok, w} = World.set_current_combatant("Thane").(w)
    {:ok, _} = Games.save_state(game.id, w, "Thane", 1, :waiting)

    {:ok, _} =
      Games.append_event(game.id, :narration, "dm", "all", %{
        text:
          "Vex cae junto al canal. El goblin resbala en la harina y Lyra alza su símbolo de plata."
      })

    {:ok, pid} = Game.ensure_started(game.id, model: %Test{})
    assert :ok = Game.await_turn(pid, "Thane")
    before = Game.world(pid)
    events = Games.count_events(game.id)
    browse(context, game, "world_panel.py", ["combat"])
    assert Game.status(pid) == :waiting
    assert Game.world(pid) == before
    assert Games.count_events(game.id) == events
  end
end
