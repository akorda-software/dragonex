defmodule Dragonex.GameAIPolicyTest do
  use ExUnit.Case, async: false
  @moduletag :capture_log
  import Dragonex.Test.Harness
  alias Dragonex.DM
  alias Dragonex.GameAI.RunPolicy
  alias ExAgent.{Models.Test, RequestError}

  test "one logical request retries one physical overload and respects Retry-After" do
    parent = self()

    model = %Test{
      script: [
        fn _, _ ->
          send(parent, {:first, System.monotonic_time(:millisecond)})

          Test.stream(
            [],
            {:error,
             %RequestError{provider: :test, reason: :http_error, status: 529, retry_after_ms: 550}}
          )
        end,
        fn _, _ ->
          send(parent, {:second, System.monotonic_time(:millisecond)})
          "respuesta privada"
        end
      ]
    }

    agent = ExAgent.new(model: RunPolicy.retry(model))

    assert {:ok, %{run_step: 1}} =
             ExAgent.run(agent, "prompt privado", deadline: RunPolicy.deadline(:dm))

    assert_received {:first, t0}
    assert_received {:second, t1}
    assert t1 - t0 >= 550
  end

  test "rate-limit cooldowns also bound the outer beat retry" do
    alias Dragonex.Game.Beat

    reason =
      {:model_request_failed,
       %RequestError{provider: :test, reason: :overloaded, status: 429, retry_after_ms: 120_000}}

    assert Beat.transient_provider_error?(reason)
    assert Beat.retry_delay(0, reason) == 120_000
  end

  test "closing request retains final_result, removes function tools and obeys the deadline" do
    parent = self()

    model = %Test{
      script: [
        fn _, params ->
          send(
            parent,
            {:projection, params.function_tools, Enum.map(params.output_tools, & &1.name)}
          )

          narration("El patio queda en silencio.")
        end
      ]
    }

    agent = DM.new(model, max_steps: 1)
    assert {:ok, %{run_step: 1}} = ExAgent.run(agent, "turno")
    assert_received {:projection, [], ["final_result"]}

    assert {:error, %ExAgent.RunError{reason: :deadline_exceeded}} =
             ExAgent.run(agent, "tarde", deadline: System.monotonic_time(:millisecond) - 1)
  end
end
