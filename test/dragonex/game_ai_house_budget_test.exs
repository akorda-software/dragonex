defmodule Dragonex.GameAIHouseBudgetTest do
  use ExUnit.Case, async: false
  @moduletag :capture_log
  alias Dragonex.{DM, Games, Repo}
  alias Dragonex.GameAI.HouseBudget
  alias ExAgent.Models.Test
  alias ExAgent.Message.Usage

  setup do
    Dragonex.Test.Sandbox.start_shared!()
    {:ok, game} = Games.create_game(title: "Prueba de límites", roster: [])
    %{game: game}
  end

  defmodule NoDispatch do
    def run(_req), do: raise("budget denied before transport")
  end

  test "a house denial pauses the Game before transport, while an own key has no house budget", %{
    game: game
  } do
    configure("DRAGONEX_HOUSE_TABLE_CENTS", "0")

    model =
      Dragonex.Models.chat_model(
        :opencode,
        "fixture",
        "synthetic",
        %{"supported_parameters" => ["tools"]},
        base_url: "http://fixture.invalid"
      )

    model = %{model | http_options: [adapter: NoDispatch]}
    own = %Dragonex.GameAI.OwnKeyModel{inner: model}
    assert is_nil(DM.new(own, game: game).spend_budget)

    pid =
      Dragonex.Test.GameFixture.start!(
        {Dragonex.Game,
         {game.id,
          [model: model, turnmaster_model: model, summarizer: %Test{}, scene_model: %Test{}]}}
      )

    assert :ok == Dragonex.Game.await(pid, &(&1.status == :paused))

    assert Enum.any?(
             Games.list_events(game.id),
             &String.contains?(&1.payload["note"] || "", "presupuesto de IA")
           )

    assert Repo.query!("SELECT count(*) FROM house_ai_charges").rows == [[0]]
  end

  defp configure(key, value) do
    old = System.get_env(key)
    System.put_env(key, value)
    on_exit(fn -> if old, do: System.put_env(key, old), else: System.delete_env(key) end)
  end

  test "table lifetime and shared user day admit and settle the same offline request" do
    for {key, value} <- [
          {"DRAGONEX_HOUSE_TABLE_CENTS", "8"},
          {"DRAGONEX_HOUSE_USER_DAILY_CENTS", "9"},
          {"DRAGONEX_HOUSE_REQUEST_CENTS", "4"}
        ] do
      configure(key, value)
    end

    run = fn id, owner ->
      usage = Usage.with_estimated_cost(%Usage{input_tokens: 20, output_tokens: 2}, 3)

      agent =
        ExAgent.new(
          model: %Test{usage: usage, label: "ok"},
          spend_budget: HouseBudget.for_game(%{id: id, user_id: owner})
        )

      ExAgent.run(agent, "turno")
    end

    assert {:ok, _} = run.(4, 9)
    assert {:ok, _} = run.(4, 9)
    assert {:error, %{reason: {:usage_limit_exceeded, :budget_cents, _}}} = run.(4, 9)
    assert {:error, %{reason: {:usage_limit_exceeded, :budget_cents, _}}} = run.(5, 9)
    Repo.query!("UPDATE house_ai_charges SET day = day - 1")
    assert {:error, %{reason: {:usage_limit_exceeded, :budget_cents, _}}} = run.(4, 9)
    assert {:ok, _} = run.(5, 9)
    assert {:ok, _} = run.(6, 10)

    assert [[4, 12_000_000]] =
             Repo.query!(
               "SELECT count(*), sum(amount)::bigint FROM house_ai_charges WHERE settled"
             ).rows
  end
end
