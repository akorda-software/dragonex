defmodule Dragonex.GameUpgradeTest do
  use ExUnit.Case, async: false
  @moduletag :capture_log

  alias Dragonex.{Archetypes, Character, Game, Games, Repo}
  alias Dragonex.Test.{GameFixture, Harness, ModelMessages}
  alias ExAgent.Models.Test

  test "a saved 2.2.2 table resumes with its world, cursor and public history" do
    Dragonex.Test.Sandbox.start_shared!()
    {:ok, game} = Games.create_game(title: "La torre", roster: [{Archetypes.fighter(), :human}])

    # Encoded by bf3e554 with its published 2.2.2 graph, before the upgrade.
    world =
      Path.expand("../fixtures/games/world-exagent-2.2.2.json", __DIR__)
      |> File.read!()
      |> Jason.decode!()

    game
    |> Ecto.Changeset.change(world: world, status: :paused, current_participant: "dm")
    |> Repo.update!()

    old_text = "El guardia alza el farol."

    {:ok, event} =
      Games.append_event(game.id, :narration, "dm", "all", %{
        turn_id: "r1-old",
        text: old_text,
        complete: true
      })

    owner = self()

    model = %Test{
      script: [
        fn messages, _ ->
          send(owner, {:history, ModelMessages.project(messages)})
          Harness.narration("El guardia abre la puerta.")
        end
      ]
    }

    pid = GameFixture.start!({Game, {game.id, [model: model]}})
    assert %{current: "dm", status: :paused, world: restored} = Game.snapshot(pid)
    assert restored.scene == "La torre del vigía"
    assert restored.elapsed_seconds == 420
    assert %Character{hp: 12} = restored.characters["Thane"]
    assert :ok = Game.resume(pid)
    assert :ok = Game.await(pid, &(&1.status == :waiting and &1.current == "Thane"))
    assert_receive {:history, messages}
    assert Enum.any?(messages, &ModelMessages.imported?(&1, old_text))
    events = Games.list_events(game.id)
    assert Enum.count(events, &(&1.id == event.id)) == 1

    assert Enum.any?(
             events,
             &(&1.seq > event.seq and &1.payload["text"] == "El guardia abre la puerta.")
           )

    assert Games.load_world(Games.get_game(game.id)) == Game.world(pid)
  end
end
