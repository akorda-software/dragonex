defmodule Dragonex.ToolArgumentRetryGuidanceTest do
  use ExUnit.Case, async: true
  alias Dragonex.AgentInstructions
  alias Dragonex.Test.ModelMessages
  alias ExAgent.{Message, Message.Part}
  @prefix "REINTENTO DE HERRAMIENTAS:"

  defp request do
    ModelMessages.request([Message.new_request([%Part.User{content: "Recojo el farol."}])])
  end

  defp project(request, flag) do
    {:ok, projected} =
      AgentInstructions.before_model_request(
        %AgentInstructions{role: "Rol actual."},
        request,
        %ExAgent.RunContext{deps: %{model_retry: flag}}
      )

    projected
  end

  defp guides(messages) do
    ModelMessages.project(messages)
    |> Enum.filter(&(&1["role"] == "engine" and String.starts_with?(&1["content"], @prefix)))
  end

  test "the rejected-arguments retry gets one schema cue without changing canonical history" do
    original = request()
    projected = project(original, :invalid_tool_arguments)
    assert [%{"content" => cue}] = guides(projected.messages)
    assert cue =~ "JSON Schema" and cue =~ "contenedor" and cue =~ "confirmados"
    assert projected.history == original.history
    again = project(projected, :invalid_tool_arguments)
    assert again.messages == projected.messages
    assert guides(original.messages) == []
  end

  test "other errors, malformed flags and first attempts never receive or expose retry feedback" do
    for flag <- [
          nil,
          false,
          :timeout,
          :request_failed,
          "invalid_tool_arguments",
          %{body: "private-provider-response"}
        ] do
      original = request()
      projected = project(original, flag)
      assert guides(projected.messages) == []
      refute inspect(projected.messages) =~ "private-provider-response"
      assert projected.history == original.history
    end
  end
end
