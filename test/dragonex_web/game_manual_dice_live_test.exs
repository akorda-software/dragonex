defmodule DragonexWeb.GameManualDiceLiveTest do
  use DragonexWeb.ConnCase, async: false
  @moduletag :capture_log

  alias Dragonex.{Accounts, Archetypes, Game, Games}
  alias DragonexWeb.GameLive.Dice

  setup do
    Dragonex.Test.Sandbox.start_shared!()

    {:ok, user} =
      Accounts.register(%{
        email: "manual-dice-#{Ecto.UUID.generate()}@dragonex.test",
        password: "password123",
        display_name: "Jugador"
      })

    conn = build_conn() |> Plug.Test.init_test_session(%{}) |> DragonexWeb.UserAuth.log_in(user)
    %{conn: conn, user: user}
  end

  test "game creation wizard lets the player pick auto vs manual cubilete when supported", %{
    conn: conn
  } do
    {:ok, view, _} = live(conn, "/games/new")
    assert has_element?(view, "#dice-mode-auto")
    assert has_element?(view, "#dice-mode-manual")

    if Dice.manual_cup_available?(assigns(view).dice_engine) do
      refute has_element?(view, "#dice-mode-manual[disabled]")
      view |> element("#dice-mode-manual") |> render_click()
      assert has_element?(view, "#dice-mode-manual[aria-pressed=true]")
      assert assigns(view).dice_roll_mode == "manual"
      assert_push_event(view, "save_dice_roll_mode", %{mode: "manual"})

      view |> element("#dice-mode-auto") |> render_click()
      assert has_element?(view, "#dice-mode-auto[aria-pressed=true]")
      assert assigns(view).dice_roll_mode == "auto"
      assert_push_event(view, "save_dice_roll_mode", %{mode: "auto"})
    else
      assert has_element?(view, "#dice-mode-manual[disabled]")
      render_hook(view, "pick_roll_mode", %{"mode" => "manual"})
      assert assigns(view).dice_roll_mode == "auto"
    end
  end

  test "LiveView manual cubilete round-trips a real Game manual roll and skip fallback", %{
    conn: conn,
    user: user
  } do
    {:ok, game} =
      Games.create_game(
        title: "Cubilete en vivo",
        scene: "Una posada silenciosa.",
        dice_engine: "3d",
        user_id: user.id,
        roster: [{Archetypes.fighter(name: "Thane"), :human}]
      )

    world = %{Games.load_world(game) | scene_refresh_pending: false}
    {:ok, _} = Games.save_state(game.id, world, "Thane", world.round, :paused)
    {:ok, pid} = Game.ensure_started(game.id, model: %ExAgent.Models.Test{})
    on_exit(fn -> Dragonex.Game.Supervisor.stop_game(game.id) end)

    {:ok, view, _} = live(conn, "/games/#{game.id}")
    engine = assigns(view).dice_engine

    if Dice.manual_cup_available?(engine) do
      assert has_element?(view, "#dice-roll-mode-toggle[aria-pressed=false]")
      view |> element("#dice-roll-mode-toggle") |> render_click()
      assert has_element?(view, "#dice-roll-mode-toggle[aria-pressed=true]")
      assert assigns(view).dice_roll_mode == "manual"
      assert_push_event(view, "save_dice_roll_mode", %{mode: "manual"})

      # 1. Game pauses a roll for Thane and sends it to the connected LiveView.
      task =
        Task.async(fn ->
          Game.request_manual_roll(pid, "Thane", :attack, "Ataque con espada", [20])
        end)

      # Wait until the LiveView processes {:manual_roll_request, req}.
      wait_until(fn -> assigns(view).dice_manual_request != nil end)
      render(view)

      assert has_element?(view, "#dice-overlay.dice-manual-active")
      assert has_element?(view, "#dice-manual-banner", "Ataque con espada")
      assert has_element?(view, "#dice-manual-banner", "1d20")
      assert has_element?(view, "#dice-skip-manual")

      stage_event = "dic_ex:roll:dice-stage-#{engine}"
      nonce = assigns(view).dice_token

      assert_push_event(view, ^stage_event, %{
        roll_mode: "manual",
        nonce: ^nonce
      })

      # 2. Client finishes the cup throw and reports landed/settled.
      if engine == "3d" do
        render_hook(view, "dic_ex:landed:dice-stage-3d", %{"nonce" => nonce, "values" => [18]})
        assert {:ok, [18]} = Task.await(task, 5_000)
      else
        render_hook(view, "dic_ex:settled:dice-stage-2d", %{"nonce" => nonce})
        assert {:ok, [v]} = Task.await(task, 5_000)
        assert v in 1..20
      end

      assert assigns(view).dice_manual_request == nil

      # 3. Skip-to-auto unblocks a pending manual roll with valid server RNG fallback.
      skip_task =
        Task.async(fn ->
          Game.request_manual_roll(pid, "Thane", :damage, "Daño", [8])
        end)

      wait_until(fn -> assigns(view).dice_manual_request != nil end)
      render(view)
      view |> element("#dice-skip-manual") |> render_click()
      assert {:ok, [fallback_val]} = Task.await(skip_task, 5_000)
      assert fallback_val in 1..8
      assert assigns(view).dice_manual_request == nil
      assert has_element?(view, "#dice-dialog[aria-hidden=true]")

      # 4. Switching to 2D while keeping manual mode active uses Manual 2D (authoritative: true).
      if engine == "3d" do
        view |> element("button[phx-click=toggle_dice_engine]") |> render_click()
        assert assigns(view).dice_engine == "2d"
        assert assigns(view).dice_roll_mode == "manual"

        task_2d =
          Task.async(fn ->
            Game.request_manual_roll(pid, "Thane", :check, "Percepción", [20])
          end)

        wait_until(fn -> assigns(view).dice_manual_request != nil end)
        render(view)
        nonce_2d = assigns(view).dice_token

        assert_push_event(view, "dic_ex:roll:dice-stage-2d", %{
          roll_mode: "manual",
          authoritative: true,
          nonce: ^nonce_2d
        })

        render_hook(view, "dic_ex:settled:dice-stage-2d", %{"nonce" => nonce_2d})
        assert {:ok, [v2d]} = Task.await(task_2d, 5_000)
        assert v2d in 1..20
      end
    else
      refute has_element?(view, "#dice-roll-mode-toggle")
    end

    # Toggling dice UI preference never mutates the persisted game or world.
    assert Game.world(pid) == world
    assert Games.load_world(Games.get_game(game.id)) == world
  end

  defp assigns(view), do: :sys.get_state(view.pid).socket.assigns

  defp wait_until(fun, attempts \\ 40) do
    cond do
      fun.() ->
        :ok

      attempts <= 0 ->
        flunk("timed out waiting for LiveView state")

      true ->
        Process.sleep(25)
        wait_until(fun, attempts - 1)
    end
  end
end
