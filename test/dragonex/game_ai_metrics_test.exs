defmodule Dragonex.GameAIMetricsTest do
  use ExUnit.Case, async: false
  @moduletag :capture_log
  import Dragonex.Test.Harness
  alias Dragonex.{Games, Repo}
  alias ExAgent.{Models.Test, RequestError}
  alias ExAgent.Message.Usage

  setup do
    Dragonex.Test.Sandbox.start_shared!()
    {:ok, game} = Games.create_game(title: "Prueba de límites", roster: [])
    %{game: game}
  end

  test "persisted metrics weight exclusive cache reads and omit all content", %{game: game} do
    usage =
      %Usage{
        input_tokens: 40,
        output_tokens: 5,
        details: %{"cached_tokens" => 50, "cache_creation_input_tokens" => 10}
      }
      |> Usage.with_estimated_cost(2.5)
      |> put_in([Access.key!(:accounting), "input_semantics"], "exclusive_cache")

    tool =
      ExAgent.Tool.new(
        name: "inspect_room",
        parameters_json_schema: %{type: "object", properties: %{}},
        call: fn _, _ -> "resultado privado" end
      )

    model = %Test{
      usage: usage,
      script: [tool_calls([call("inspect_room", %{})]), "respuesta privada"]
    }

    agent = ExAgent.new(model: model, tools: [tool], name: "dragonex/#{game.id}/dm")
    assert {:ok, _} = ExAgent.run(agent, "prompt privado")

    error = %RequestError{
      provider: :test,
      reason: :http_error,
      status: 400,
      body: "cuerpo privado"
    }

    bad = %{agent | model: %Test{script: [Test.stream([], {:error, error})]}}
    assert {:error, _} = ExAgent.run(bad, "prompt privado")
    assert %{ai: m} = Mix.Tasks.Dragonex.Metrics.analyze(game.id)
    assert m.requests == 3 and length(m.request_ms) == 3
    assert m.tools == 1 and m.steps == 3

    assert m.tokens == %{
             "input_tokens" => 80,
             "output_tokens" => 10,
             "cache_read_tokens" => 100,
             "cache_write_tokens" => 20
           }

    assert m.cache_ratio == 0.5
    assert m.cost_cents == 5
    assert m.errors == %{"request_error" => 1}
    refute inspect(Repo.query!("SELECT * FROM ai_measurements").rows) =~ "privad"
  end
end
