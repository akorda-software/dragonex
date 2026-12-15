defmodule DragonexWeb.ActionChoiceLiveTest do
  use DragonexWeb.ConnCase, async: false
  @moduletag :capture_log

  alias Dragonex.{Accounts, Archetypes, Game, Games, Item, Monsters, Spell, Weapon, World}

  setup do
    Dragonex.Test.Sandbox.start_shared!()

    {:ok, user} =
      Accounts.register(%{
        email: "choice-#{Ecto.UUID.generate()}@dragonex.test",
        password: "password123",
        display_name: "Jugador"
      })

    conn = build_conn() |> Plug.Test.init_test_session(%{}) |> DragonexWeb.UserAuth.log_in(user)
    %{conn: conn, user: user}
  end

  defp create_combat_game(user, hero, enemies, opts) do
    locale = Keyword.get(opts, :locale, "es")
    current = Keyword.get(opts, :current, hero.name)
    status = Keyword.get(opts, :status, :waiting)
    spell_slots = Keyword.get(opts, :spell_slots, %{})
    extra_allies = Keyword.get(opts, :allies, [])

    roster =
      [{hero, :human}] ++
        Enum.map(extra_allies, &{&1, :ai}) ++
        Enum.map(enemies, &{&1, :ai})

    {:ok, game} =
      Games.create_game(
        title: "Selector",
        scene: "Una cueva",
        locale: locale,
        user_id: user.id,
        roster: roster
      )

    world = Games.load_world(game)
    order = Enum.map(roster, fn {c, _} -> c.name end)
    {:ok, world} = World.begin_combat(order).(world)
    world = %{world | spell_slots: Map.merge(world.spell_slots, spell_slots)}

    {:ok, game} = Games.save_state(game.id, world, current, 1, status, %{})
    game
  end

  defp armed_fighter do
    %{
      Archetypes.fighter()
      | weapons: [
          %Weapon{name: "longsword", dice: "1d8", damage_type: "slashing", attack_ability: :str},
          %Weapon{
            name: "shortbow",
            dice: "1d6",
            damage_type: "piercing",
            attack_ability: :dex,
            ranged: true
          }
        ],
        inventory: [%Item{name: "arrows", kind: :gear, qty: 10}]
    }
  end

  defp goblins do
    [
      %{Monsters.goblin() | name: "Goblin 1", hp: 7, max_hp: 7},
      %{Monsters.goblin() | name: "Goblin 2", hp: 4, max_hp: 7}
    ]
  end

  test "generic attack opens weapon + target selector without consuming the turn until confirmed",
       %{conn: conn, user: user} do
    game = create_combat_game(user, armed_fighter(), goblins(), status: :paused)
    {:ok, view, _} = live(conn, "/games/#{game.id}")

    view |> form("#player-input", text: "Ataco con todo") |> render_submit()

    assert has_element?(view, "#action-choice-modal")
    assert has_element?(view, "#action-choice-title", "¿Con qué arma atacas?")
    assert has_element?(view, "#action-choice-confirm[disabled]")
    # Original declaration is preserved and nothing was queued or sent to Game yet.
    assert Enum.filter(Games.recent_events(game.id, 10), &(&1.type == :action)) == []
    pid = Dragonex.Game.Supervisor.whereis(game.id)
    assert Game.snapshot(pid).intents == %{}
    assert has_element?(view, "#player-input-text[value='Ataco con todo']")

    # Clicking confirm early does nothing.
    render_click(view, "action_choice_confirm")
    assert has_element?(view, "#action-choice-modal")

    # Select weapon + target -> live preview appears and confirm enables.
    view |> element("button[phx-value-id='weapon:longsword']") |> render_click()
    assert has_element?(view, "#action-choice-confirm[disabled]")

    view |> element("button[phx-value-target='Goblin 2']") |> render_click()
    refute has_element?(view, "#action-choice-confirm[disabled]")

    assert has_element?(
             view,
             ".ac-preview",
             "Ataco con todo (con Espada larga contra Goblin 2)"
           )

    view |> element("#action-choice-confirm") |> render_click()
    refute has_element?(view, "#action-choice-modal")

    assert_push_event(view, "action_accepted", %{
      text: "Ataco con todo (con Espada larga contra Goblin 2)",
      draft: "Ataco con todo"
    })

    # In paused status, Game queues the enriched declaration cleanly.
    assert Game.snapshot(pid).intents["Thane"] ==
             "Ataco con todo (con Espada larga contra Goblin 2)"
  end

  test "active turn confirmation resolves the enriched declaration immediately", %{
    conn: conn,
    user: user
  } do
    game = create_combat_game(user, armed_fighter(), goblins(), status: :waiting)
    {:ok, view, _} = live(conn, "/games/#{game.id}")

    view |> form("#player-input", text: "Ataco con todo") |> render_submit()
    assert has_element?(view, "#action-choice-modal")
    refute has_element?(view, ".ac-queue-pill")
    assert has_element?(view, "#action-choice-confirm", "Actuar")

    view |> element("button[phx-value-id='weapon:longsword']") |> render_click()
    view |> element("button[phx-value-target='Goblin 1']") |> render_click()
    view |> element("#action-choice-confirm") |> render_click()

    refute has_element?(view, "#action-choice-modal")

    pid = Dragonex.Game.Supervisor.whereis(game.id)

    assert :ok ==
             Game.await(
               pid,
               fn _ ->
                 Games.recent_events(game.id, 20)
                 |> Enum.any?(fn e ->
                   e.type == :action and e.actor == "Thane" and
                     e.payload["text"] == "Ataco con todo (con Espada larga contra Goblin 1)"
                 end)
               end,
               5_000
             )
  end

  test "cancelling or pressing Escape closes the selector and preserves the player's draft", %{
    conn: conn,
    user: user
  } do
    game = create_combat_game(user, armed_fighter(), goblins(), status: :paused)
    {:ok, view, _} = live(conn, "/games/#{game.id}")

    view |> form("#player-input", text: "Ataco con todo") |> render_submit()
    assert has_element?(view, "#action-choice-modal")

    view |> element(".ac-btn-cancel") |> render_click()
    refute has_element?(view, "#action-choice-modal")
    assert has_element?(view, "#player-input-text[value='Ataco con todo']")

    # Re-open and close with Escape.
    view |> form("#player-input", text: "Ataco con todo") |> render_submit()
    assert has_element?(view, "#action-choice-modal")
    render_keydown(view, "action_choice_keydown", %{"key" => "Escape"})
    refute has_element?(view, "#action-choice-modal")
    assert has_element?(view, "#player-input-text[value='Ataco con todo']")
  end

  test "send as written submits the original text untouched", %{conn: conn, user: user} do
    game = create_combat_game(user, armed_fighter(), goblins(), status: :paused)
    {:ok, view, _} = live(conn, "/games/#{game.id}")

    view |> form("#player-input", text: "Ataco con todo") |> render_submit()
    assert has_element?(view, "#action-choice-modal")

    view |> element(".ac-btn-raw") |> render_click()
    refute has_element?(view, "#action-choice-modal")

    pid = Dragonex.Game.Supervisor.whereis(game.id)
    assert Game.snapshot(pid).intents["Thane"] == "Ataco con todo"
  end

  test "off-turn declaration shows queued badge and queues enriched intent", %{
    conn: conn,
    user: user
  } do
    game = create_combat_game(user, armed_fighter(), goblins(), current: "dm", status: :paused)
    {:ok, view, _} = live(conn, "/games/#{game.id}")

    view |> form("#player-input", text: "Ataco con todo") |> render_submit()
    assert has_element?(view, ".ac-queue-pill", "Se encolará para tu turno")
    assert has_element?(view, "#action-choice-confirm", "Declarar")

    view |> element("button[phx-value-id='weapon:shortbow']") |> render_click()
    view |> element("button[phx-value-target='Goblin 1']") |> render_click()
    view |> element("#action-choice-confirm") |> render_click()

    pid = Dragonex.Game.Supervisor.whereis(game.id)

    assert Game.snapshot(pid).intents["Thane"] ==
             "Ataco con todo (con Arco corto contra Goblin 1)"
  end

  test "spell selector shows upcasting slots and dynamic targets in English locale", %{
    conn: conn,
    user: user
  } do
    lyra = %{
      Archetypes.wizard()
      | name: "Lyra",
        level: 3,
        spells: [
          %Spell{
            name: "magic missile",
            level: 1,
            kind: :automatic,
            casting_ability: :int,
            dice: "3d4+3",
            damage_type: "force"
          },
          %Spell{name: "shield", level: 1, kind: :automatic, casting_ability: :int}
        ]
    }

    game =
      create_combat_game(user, lyra, goblins(),
        locale: "en",
        status: :paused,
        spell_slots: %{"Lyra" => %{1 => 2, 2 => 1}}
      )

    {:ok, view, _} = live(conn, "/games/#{game.id}")

    view |> form("#player-input", text: "I cast a spell") |> render_submit()
    assert has_element?(view, "#action-choice-title", "Which spell do you cast?")

    view |> element("button[phx-value-id='spell:magic missile']") |> render_click()
    assert has_element?(view, ".ac-slots button[phx-value-level='2']")
    assert has_element?(view, "button[phx-value-target='Goblin 1']")

    view |> element(".ac-slots button[phx-value-level='2']") |> render_click()
    view |> element("button[phx-value-target='Goblin 1']") |> render_click()

    assert has_element?(
             view,
             ".ac-preview",
             "I cast a spell (Magic Missile at level 2 against Goblin 1)"
           )

    view |> element("#action-choice-confirm") |> render_click()
    pid = Dragonex.Game.Supervisor.whereis(game.id)

    assert Game.snapshot(pid).intents["Lyra"] ==
             "I cast a spell (Magic Missile at level 2 against Goblin 1)"
  end

  test "forged item/target events are ignored and live update closes modal when switching to DM view",
       %{conn: conn, user: user} do
    game = create_combat_game(user, armed_fighter(), goblins(), status: :paused)
    {:ok, view, _} = live(conn, "/games/#{game.id}")

    view |> form("#player-input", text: "Ataco con todo") |> render_submit()
    assert has_element?(view, "#action-choice-modal")

    render_click(view, "action_choice_select_item", %{"id" => "weapon:forged"})
    render_click(view, "action_choice_select_target", %{"target" => "Dragon"})
    assert has_element?(view, "#action-choice-confirm[disabled]")

    # Switching to DM view refreshes and closes the player's modal.
    view |> element("a", "DM") |> render_click()
    refute has_element?(view, "#action-choice-modal")
  end
end
