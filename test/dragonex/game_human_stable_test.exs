defmodule Dragonex.GameHumanStableTest do
  # r6 tavern: the human's rogue stayed stable and unconscious for ~180 events
  # because nobody moved the clock. The DM turn now has to advance it.
  use ExUnit.Case, async: false
  @moduletag :capture_log
  import Dragonex.Test.Harness
  alias Dragonex.{Archetypes, Game, Games, World}
  alias ExAgent.Models.Test
  alias Dragonex.Test.ModelMessages

  setup do
    Dragonex.Test.Sandbox.start_shared!()
    :ok
  end

  test "a stable human PC wakes because the DM is told to advance the clock" do
    {:ok, game} =
      Games.create_game(
        title: "Nadie espera para siempre",
        scene: "Una ladera pedregosa tras la escaramuza.",
        roster: [{Archetypes.fighter(), :ai}, {Archetypes.rogue(), :human}]
      )

    world = Games.load_world(game)

    world =
      world
      |> put_in([Access.key(:characters), "Vex", Access.key(:hp)], 0)
      |> put_in(
        [Access.key(:characters), "Vex", Access.key(:death_saves)],
        %{successes: 3, fails: 0}
      )
      |> Dragonex.WorldClock.track("Vex", "stable_recovery", 3600)

    {:ok, _} =
      Games.save_state(game.id, %{world | scene_refresh_pending: false}, "dm", 1, :paused)

    parent = self()

    model = %Test{
      script: [
        fn messages, _ ->
          send(parent, {:dm_prompt, ModelMessages.project(messages)})
          tool_calls([call("advance_time", %{"seconds" => 3600})])
        end,
        narration("Pasa una hora al abrigo de las rocas y Vex abre los ojos.")
      ]
    }

    tm = %Test{script: [tool_calls([call("give_turn_to", %{"participant" => "Vex"})]), "listo"]}

    pid =
      Dragonex.Test.GameFixture.start!(
        {Game,
         {game.id,
          [
            model: model,
            scene_model: %Test{label: "Sin cambios de escena."},
            turnmaster_model: tm
          ]}}
      )

    assert :ok == Game.resume(pid)
    assert :ok == Game.await(pid, &(&1.status == :waiting and &1.current == "Vex"), 5_000)
    assert :ok == Game.pause(pid)

    assert_receive {:dm_prompt, wire}
    prompt = Enum.map_join(wire, "\n", &(&1["content"] || ""))
    assert prompt =~ "AVANCE OBLIGATORIO: Vex está inconsciente pero estable"

    woke = Game.world(pid)
    assert woke.characters["Vex"].hp == 1
    assert woke.elapsed_seconds >= 3600
    refute World.stable?(woke.characters["Vex"])
  end

  test "if the DM ignores the advance order, the engine moves the clock on its next turn" do
    {:ok, game} =
      Games.create_game(
        title: "El reloj no espera",
        scene: "Una ladera pedregosa tras la escaramuza.",
        roster: [{Archetypes.fighter(), :ai}, {Archetypes.rogue(), :human}]
      )

    world =
      game
      |> Games.load_world()
      |> put_in([Access.key(:characters), "Vex", Access.key(:hp)], 0)
      |> put_in(
        [Access.key(:characters), "Vex", Access.key(:death_saves)],
        %{successes: 3, fails: 0}
      )
      |> Dragonex.WorldClock.track("Vex", "stable_recovery", 3600)

    {:ok, _} =
      Games.save_state(game.id, %{world | scene_refresh_pending: false}, "dm", 1, :paused)

    parent = self()

    capture = fn text ->
      fn messages, _ ->
        send(parent, {:dm_prompt, ModelMessages.project(messages)})
        narration(text)
      end
    end

    model = %Test{
      script: [
        capture.("El sol cae sobre la ladera mientras Thane vigila."),
        capture.("Al cabo de una hora, Vex parpadea y abre los ojos.")
      ]
    }

    tm = %Test{
      script: [
        tool_calls([call("give_turn_to", %{"participant" => "dm"})]),
        "listo",
        tool_calls([call("give_turn_to", %{"participant" => "Vex"})]),
        "listo"
      ]
    }

    pid =
      Dragonex.Test.GameFixture.start!(
        {Game,
         {game.id,
          [
            model: model,
            scene_model: %Test{label: "Sin cambios de escena."},
            turnmaster_model: tm
          ]}}
      )

    assert :ok == Game.resume(pid)
    assert :ok == Game.await(pid, &(&1.status == :waiting and &1.current == "Vex"), 5_000)
    assert :ok == Game.pause(pid)

    assert_receive {:dm_prompt, first}
    assert Enum.map_join(first, "\n", &(&1["content"] || "")) =~ "AVANCE OBLIGATORIO"
    assert_receive {:dm_prompt, second}
    assert Enum.map_join(second, "\n", &(&1["content"] || "")) =~ "Vex ACABA DE DESPERTAR"

    woke = Game.world(pid)
    assert woke.characters["Vex"].hp == 1
    assert woke.elapsed_seconds >= 3600

    notes = for e <- Games.recent_events(game.id, 80), e.type == :system, do: e.payload["note"]
    assert Enum.any?(notes, &(&1 =~ "Vex recupera la consciencia con 1 PG"))
  end

  describe "StableRecovery.step/3" do
    alias Dragonex.Game.StableRecovery

    test "a human is forced on the second DM turn, a companion on the third (r13 F)" do
      recovery = {"Thane", 3600}

      assert {:wait, {"Thane", 1}} = StableRecovery.step(nil, :human, recovery)
      assert {:force, "Thane", 3600} = StableRecovery.step({"Thane", 1}, :human, recovery)

      assert {:wait, {"Thane", 1}} = StableRecovery.step(nil, :companion, recovery)
      assert {:wait, {"Thane", 2}} = StableRecovery.step({"Thane", 1}, :companion, recovery)
      assert {:force, "Thane", 3600} = StableRecovery.step({"Thane", 2}, :companion, recovery)
    end

    test "another PC, no stable PC or no recovery starts over" do
      assert {:wait, {"Vex", 1}} = StableRecovery.step({"Thane", 2}, :companion, {"Vex", 60})
      assert :clear = StableRecovery.step({"Thane", 2}, nil, {"Thane", 60})
      assert :clear = StableRecovery.step({"Thane", 2}, :companion, nil)
    end
  end
end
