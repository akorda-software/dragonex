defmodule Dragonex.AgentWorldRefreshTest do
  use ExUnit.Case, async: true
  import Dragonex.Test.Harness
  alias Dragonex.Game.SessionState
  alias Dragonex.{AgentInstructions, Archetypes, World}
  alias Dragonex.Test.ModelMessages
  alias ExAgent.{Message, Message.Part, Session}
  alias ExAgent.Session.SharedState

  @prefix "WORLD VIGENTE:"

  defp state(shared, step) do
    %ExAgent.RunContext{
      run_step: step,
      deps: %{
        state: shared,
        beat: %{actor: "Thane"},
        participant_kinds: %{"Thane" => :human}
      }
    }
  end

  defp request do
    ModelMessages.request([
      Message.new_request([%Part.User{content: "WORLD antiguo: no tengo farol."}])
    ])
  end

  defp project(request, ctx) do
    {:ok, projected} =
      AgentInstructions.before_model_request(
        %AgentInstructions{role: "Reglas del personaje."},
        request,
        ctx
      )

    projected
  end

  defp snapshots(messages) do
    messages
    |> ModelMessages.project()
    |> Enum.filter(&(&1["role"] == "engine" and String.starts_with?(&1["content"], @prefix)))
  end

  test "continuations read the committed inventory and replace only their transient snapshot" do
    world = World.new(characters: %{"Thane" => Archetypes.fighter()})

    session =
      start_supervised!(
        {Session, shared_state: world, policy: :round_robin, participants: [p("Thane")]}
      )

    assert {:ok, _} = Session.start(session)
    shared = SharedState.new(session, "Thane")
    assert {:ok, _} = SharedState.propose_change(shared, World.grant_item("Thane", "farol", 1))
    ctx = state(shared, 2)
    original = request()
    committed = SessionState.world!(shared)
    projected = project(original, ctx)
    assert [%{"content" => fresh}] = snapshots(projected.messages)
    assert fresh =~ "farol ×1" and fresh =~ "jugadores humanos"
    assert Map.delete(projected, :messages) == Map.delete(original, :messages)
    assert SessionState.world!(shared) == committed
    assert snapshots(original.messages) == []

    assert {:ok, _} =
             SharedState.propose_change(shared, World.grant_item("Thane", "farol", 1, true))

    updated = project(projected, ctx)
    assert [%{"content" => current}] = snapshots(updated.messages)
    assert current =~ "farol ×2"
    refute current =~ "farol ×1"
    assert updated.history == original.history
  end

  test "first requests and contexts outside a game beat do not read the shared handle" do
    dead = spawn(fn -> :ok end)
    ref = Process.monitor(dead)
    assert_receive {:DOWN, ^ref, :process, ^dead, _}
    original = state(SharedState.new(dead, "Thane"), 1)

    for ctx <- [
          original,
          %{original | run_step: 2, deps: Map.delete(original.deps, :beat)},
          %{original | run_step: 2, deps: Map.delete(original.deps, :participant_kinds)},
          %{original | run_step: 2, deps: %{original.deps | beat: %{actor: ""}}}
        ] do
      original = request()
      projected = project(original, ctx)
      assert snapshots(projected.messages) == []
      assert projected.history == original.history
    end
  end

  test "a non-World shared state is not rendered as a game snapshot" do
    session =
      start_supervised!(
        {Session, shared_state: %{unrelated: true}, policy: :round_robin, participants: []}
      )

    ctx = state(SharedState.new(session, "Thane"), 2)
    original = request()
    projected = project(original, ctx)
    assert snapshots(projected.messages) == []
    assert projected.history == original.history
  end
end
