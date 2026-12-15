defmodule Dragonex.GameRejectedDeclarationTest do
  @moduledoc """
  A human declaration the engine rejects (a weapon the PC does not carry) and
  that rolls no dice must still tell the player why: the resolver's closing
  sentence is published as the DM's consequence instead of vanishing.
  """
  use ExUnit.Case, async: false
  @moduletag :capture_log

  import Dragonex.Test.Harness

  alias Dragonex.{Archetypes, Games, Game, Monsters}
  alias ExAgent.Models.Test

  setup do
    Dragonex.Test.Sandbox.start_shared!()
    :ok
  end

  @why "Thane no lleva ningún arco: solo tiene a mano su espada larga."

  test "a rejected declaration without dice publishes the resolver's explanation" do
    {:ok, game} =
      Games.create_game(
        title: "rejected",
        scene: "a torchlit ruin",
        roster: [{Archetypes.fighter(), :human}, {Monsters.goblin(), :ai}],
        initiative: ["Thane", "goblin"]
      )

    script = [
      tool_calls([
        call("make_attack", %{
          "attacker" => "Thane",
          "target" => "goblin",
          "weapon" => "longbow",
          "mode" => "normal"
        })
      ]),
      narration(@why)
    ]

    pid =
      Dragonex.Test.GameFixture.start!(
        {Game, {game.id, [model: %Test{script: script}, roller: fn _ -> 10 end]}}
      )

    assert :ok == Game.await(pid, &(&1.status == :waiting and &1.current == "Thane"))
    assert {:ok, :resolving} = Game.declare(pid, "Thane", "Disparo mi arco largo al goblin.")

    consequence =
      poll_until(
        fn ->
          Games.list_events(game.id)
          |> Enum.find(&(&1.type == :narration and &1.payload["kind"] == "consequence"))
        end,
        &(&1 != nil),
        5_000
      )

    assert consequence && consequence.actor == "dm" && consequence.payload["text"] == @why
    assert Game.world(pid).characters["goblin"].hp == Monsters.goblin().hp
    Game.pause(pid)
  end

  test "a declared spell the resolver refuses without any tool still gets its explanation" do
    {:ok, game} =
      Games.create_game(
        title: "self-refused",
        scene: "an arena with an amber silhouette painted on the far wall",
        roster: [{Archetypes.wizard(), :human}, {Monsters.goblin(), :ai}],
        initiative: ["Lyra", "goblin"]
      )

    why = "La silueta ámbar es pintura en el muro: el proyectil de Lyra no tiene a qué dirigirse."

    pid =
      Dragonex.Test.GameFixture.start!(
        {Game, {game.id, [model: %Test{script: [narration(why)]}, roller: fn _ -> 10 end]}}
      )

    assert :ok == Game.await(pid, &(&1.status == :waiting and &1.current == "Lyra"))

    assert {:ok, :resolving} =
             Game.declare(pid, "Lyra", "Lanzo un proyectil mágico sobre la silueta ámbar.")

    consequence =
      poll_until(
        fn ->
          Games.list_events(game.id)
          |> Enum.find(&(&1.type == :narration and &1.payload["kind"] == "consequence"))
        end,
        &(&1 != nil),
        5_000
      )

    assert consequence && consequence.payload["text"] == why
    Game.pause(pid)
  end

  test "a rolled search's outcome restating the declared action is published (r9 B)" do
    {:ok, game} =
      Games.create_game(
        title: "rolled search",
        scene: "a ditch below the palisade",
        roster: [{Archetypes.rogue(), :human}, {Archetypes.fighter(), :ai}]
      )

    world = Games.load_world(game)
    {:ok, _} = Games.save_state(game.id, world, "Vex", world.round, :paused)

    outcome =
      "Vex baja por la escalera y registra la zanja: encuentra huellas de botas frescas hacia la ladera."

    script = [
      tool_calls([
        call("ability_check", %{"who" => "Vex", "ability" => "perception", "dc" => 12})
      ]),
      narration(outcome)
    ]

    pid =
      Dragonex.Test.GameFixture.start!(
        {Game, {game.id, [model: %Test{script: script}, roller: fn _ -> 15 end]}}
      )

    assert :ok == Game.resume(pid)
    assert :ok == Game.await(pid, &(&1.status == :waiting and &1.current == "Vex"))

    assert {:ok, :resolving} =
             Game.declare(pid, "Vex", "Bajo por la escalera y busco huellas en la zanja.")

    consequence =
      poll_until(
        fn ->
          Games.list_events(game.id)
          |> Enum.find(&(&1.type == :narration and &1.payload["kind"] == "consequence"))
        end,
        &(&1 != nil),
        5_000
      )

    assert consequence && consequence.payload["text"] == outcome
    Game.pause(pid)
  end

  defp poll_until(fun, ok?, timeout) do
    deadline = System.monotonic_time(:millisecond) + timeout

    Stream.repeatedly(fn ->
      value = fun.()
      if ok?.(value), do: value, else: Process.sleep(25) && nil
    end)
    |> Enum.find(fn value -> value || System.monotonic_time(:millisecond) > deadline end)
  end
end
