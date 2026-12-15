defmodule Dragonex.GameDyingOutOfCombatTest do
  # r8 mill: the fight closed with Lyra dying and four Medicine attempts
  # followed without a single death save. Each DM turn now rolls one.
  use ExUnit.Case, async: false
  @moduletag :capture_log
  import Dragonex.Test.Harness
  alias Dragonex.{Archetypes, Game, Games}
  alias ExAgent.Models.Test
  alias Dragonex.Test.ModelMessages

  setup do
    Dragonex.Test.Sandbox.start_shared!()
    :ok
  end

  test "a dying PC out of combat gets an engine death save at the DM's turn" do
    {:ok, game} =
      Games.create_game(
        title: "La vida se escapa",
        scene: "Un molino en silencio tras la pelea.",
        roster: [{Archetypes.fighter(), :ai}, {Archetypes.wizard(), :ai}]
      )

    world =
      game
      |> Games.load_world()
      |> put_in([Access.key(:characters), "Lyra", Access.key(:hp)], 0)
      |> put_in(
        [Access.key(:characters), "Lyra", Access.key(:death_saves)],
        %{successes: 0, fails: 1}
      )

    {:ok, _} =
      Games.save_state(game.id, %{world | scene_refresh_pending: false}, "dm", 1, :paused)

    parent = self()

    model = %Test{
      script: [
        fn messages, _ ->
          send(parent, {:dm_prompt, ModelMessages.project(messages)})
          narration("Lyra tiembla en el suelo de harina; su aliento aún no se apaga.")
        end
      ]
    }

    tm = %Test{script: [tool_calls([call("give_turn_to", %{"participant" => "Thane"})]), "listo"]}

    pid =
      Dragonex.Test.GameFixture.start!(
        {Game,
         {game.id,
          [
            model: model,
            roller: fn _ -> 12 end,
            scene_model: %Test{label: "Sin cambios de escena."},
            turnmaster_model: tm
          ]}}
      )

    assert :ok == Game.resume(pid)
    assert_receive {:dm_prompt, wire}, 5_000
    assert :ok == Game.pause(pid)

    prompt = Enum.map_join(wire, "\n", &(&1["content"] || ""))
    assert prompt =~ "SALVACIÓN DE MUERTE YA TIRADA"
    assert prompt =~ "(éxitos 1/3 · fallos 1/3)"

    assert Game.world(pid).characters["Lyra"].death_saves == %{successes: 1, fails: 1}

    events = Games.list_events(game.id)
    assert Enum.any?(events, &(&1.type == :dice and &1.payload["timing"] == "death_save"))
    assert Enum.any?(events, &(&1.type == :system and &1.payload["note"] =~ "éxitos 1/3"))
  end
end
