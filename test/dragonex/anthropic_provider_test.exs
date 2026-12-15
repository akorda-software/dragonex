defmodule Dragonex.AnthropicProviderTest do
  @moduledoc """
  The official Anthropic API through ReqLLM's Messages profile: the request
  body a table would send, inspected offline through a transport fixture.
  """
  use ExUnit.Case, async: false

  alias Dragonex.{AgentInstructions, AIProviders, Models}
  alias ExAgent.Tool

  defmodule Transport do
    def run(request), do: Application.fetch_env!(:dragonex, :anthropic_http_fixture).(request)
  end

  @env ~w(ANTHROPIC_API_KEY OPENROUTER_API_KEY DRAGONEX_PROVIDER DRAGONEX_HOUSE_MODEL
          DRAGONEX_HOUSE_FALLBACK_MODELS DRAGONEX_SERVER_MODELS
          DRAGONEX_MODEL DRAGONEX_SUMMARIZER_MODEL DRAGONEX_TURNMASTER_MODEL
          DRAGONEX_ANTHROPIC_THINKING)

  setup do
    saved = Map.new(@env, &{&1, System.get_env(&1)})
    previous = Application.get_env(:dragonex, :anthropic_http_fixture)

    on_exit(fn ->
      Enum.each(saved, fn
        {k, nil} -> System.delete_env(k)
        {k, v} -> System.put_env(k, v)
      end)

      if previous,
        do: Application.put_env(:dragonex, :anthropic_http_fixture, previous),
        else: Application.delete_env(:dragonex, :anthropic_http_fixture)
    end)

    :ok
  end

  test "Anthropic is the default provider and Haiku 5.5 plays every role" do
    Enum.each(@env, &System.delete_env/1)
    assert Models.provider() == :anthropic
    assert Models.model() == "claude-haiku-5-5"

    System.put_env("ANTHROPIC_API_KEY", "synthetic")
    System.delete_env("DRAGONEX_HOUSE_MODEL")
    models = Models.house_models()
    assert models[:model] == models[:summarizer]
    assert models[:model] == models[:turnmaster_model]
    assert %ExAgent.Models.ReqLLM{profile: :anthropic_messages_v1} = models[:model]
    assert models[:model].model == "anthropic:claude-haiku-5-5"
    assert models[:model].reasoning_mode == :enabled
    assert models[:model].reasoning_effort == "low"
    assert models[:model].prompt_cache == true

    for role <- [:dm, :summarizer, :turnmaster] do
      model = apply(Models, role, [])
      assert %ExAgent.Models.ReqLLM{profile: :anthropic_messages_v1} = model
      assert model.model == "anthropic:claude-haiku-5-5"
    end

    System.put_env("ANTHROPIC_API_KEY", "")
    assert Models.house_models() == []
    assert %ExAgent.Models.Test{} = Models.dm()
  end

  test "DRAGONEX_ANTHROPIC_THINKING picks the effort or switches thinking off" do
    for {value, expected} <- [{nil, "low"}, {"medium", "medium"}, {"OFF", :off}, {"bogus", "low"}] do
      if value,
        do: System.put_env("DRAGONEX_ANTHROPIC_THINKING", value),
        else: System.delete_env("DRAGONEX_ANTHROPIC_THINKING")

      assert Models.anthropic_thinking() == expected
    end

    assert Models.anthropic_model("claude-haiku-5-5", "k", thinking: :off).reasoning_mode ==
             :disabled
  end

  test "sampling parameters never reach a Claude request" do
    model = Models.anthropic_model("claude-haiku-5-5", "synthetic")

    assert Models.request_settings(model, [max_tokens: 10, temperature: 0.7, top_p: 0.9], nil) ==
             [max_tokens: 10]
  end

  test "a player's own Anthropic key uses the native profile" do
    model = AIProviders.model("anthropic", "claude-haiku-5-5", "player-key", nil)
    assert model.profile == :anthropic_messages_v1
    assert model.prompt_cache == true
  end

  test "every request of a tool run repeats the same cached system prefix" do
    owner = self()
    counter = start_supervised!({Agent, fn -> 0 end})

    Application.put_env(:dragonex, :anthropic_http_fixture, fn request ->
      n = Agent.get_and_update(counter, &{&1, &1 + 1})
      send(owner, {:anthropic_http, n, Jason.decode!(IO.iodata_to_binary(request.body))})

      {content, stop} =
        if n == 0,
          do:
            {[
               %{
                 "type" => "tool_use",
                 "id" => "toolu_1",
                 "name" => "remember",
                 "input" => %{"arguments" => %{"value" => 7}}
               }
             ], "tool_use"},
          else: {[%{"type" => "text", "text" => "La noria gira despacio."}], "end_turn"}

      body = %{
        "id" => "msg_#{n}",
        "type" => "message",
        "role" => "assistant",
        "model" => "claude-haiku-5-5",
        "content" => content,
        "stop_reason" => stop,
        "usage" => %{
          "input_tokens" => 20,
          "output_tokens" => 5,
          "cache_read_input_tokens" => if(n == 0, do: 0, else: 900),
          "cache_creation_input_tokens" => if(n == 0, do: 900, else: 0)
        }
      }

      {request,
       Req.Response.new(
         status: 200,
         headers: [{"content-type", "application/json"}],
         body: Jason.encode!(body)
       )}
    end)

    model = %{
      Models.anthropic_model("claude-haiku-5-5", "synthetic")
      | base_url: "https://fixture.invalid",
        http_options: [adapter: Transport]
    }

    tool =
      Tool.new(
        name: "remember",
        parameters_json_schema: %{
          type: "object",
          properties: %{value: %{type: "integer"}},
          required: ["value"],
          additionalProperties: false
        },
        call: fn _ctx, _args -> "recordado" end
      )

    role = "Eres el narrador de la mesa."

    agent =
      ExAgent.new(
        model: model,
        instructions: role,
        tools: [tool],
        model_settings: Models.request_settings(model, [max_tokens: 256, temperature: 0.7], nil),
        capabilities: [%AgentInstructions{role: role}]
      )

    assert {:ok, result} = ExAgent.run(agent, "Describe la noria.")
    assert result.output == "La noria gira despacio."

    assert_receive {:anthropic_http, 0, first}
    assert_receive {:anthropic_http, 1, second}

    for body <- [first, second] do
      assert body["model"] == "claude-haiku-5-5"
      refute Map.has_key?(body, "temperature")
      refute Map.has_key?(body, "top_p")
      assert body["thinking"]["type"] in ["adaptive", "enabled"]
      assert Jason.encode!(body["system"]) =~ role
      assert Jason.encode!(body["system"]) =~ "cache_control"
      refute Jason.encode!(body["system"]) =~ AgentInstructions.engine_note_mark()
      assert List.last(body["messages"])["role"] == "user"
    end

    # The stable prefix (tools + system) is byte-identical across steps.
    assert first["system"] == second["system"]
    assert first["tools"] == second["tools"]
  end

  test "house_models fails over from Anthropic 400 (out of credits) to Muse Ember free, then paid" do
    Enum.each(@env, &System.delete_env/1)
    System.put_env("ANTHROPIC_API_KEY", "ant-synthetic")
    System.put_env("OPENROUTER_API_KEY", "or-synthetic")

    owner = self()

    Application.put_env(:dragonex, :anthropic_http_fixture, fn request ->
      body = Jason.decode!(IO.iodata_to_binary(request.body))
      send(owner, {:attempt, request.url.host, body["model"]})

      case body["model"] do
        "claude-haiku-5-5" ->
          {request,
           Req.Response.new(
             status: 400,
             headers: [{"content-type", "application/json"}],
             body:
               Jason.encode!(%{
                 "type" => "error",
                 "error" => %{
                   "type" => "invalid_request_error",
                   "message" => "Your credit balance is too low to access the Anthropic API."
                 }
               })
           )}

        "meta/muse-ember-1.1:free" ->
          {request,
           Req.Response.new(
             status: 404,
             headers: [{"content-type", "application/json"}],
             body:
               Jason.encode!(%{
                 "error" => %{"message" => "No endpoints found for meta/muse-ember-1.1:free."}
               })
           )}

        "meta/muse-ember-1.1" ->
          {request,
           Req.Response.new(
             status: 404,
             headers: [{"content-type", "application/json"}],
             body:
               Jason.encode!(%{
                 "error" => %{"message" => "No endpoints found for meta/muse-ember-1.1."}
               })
           )}

        "meta/muse-ember" ->
          {request,
           Req.Response.new(
             status: 200,
             headers: [{"content-type", "application/json"}],
             body:
               Jason.encode!(%{
                 "id" => "chatcmpl-paid-1",
                 "model" => "meta/muse-ember",
                 "choices" => [
                   %{
                     "index" => 0,
                     "message" => %{
                       "role" => "assistant",
                       "content" => "La antorcha sigue ardiendo."
                     },
                     "finish_reason" => "stop"
                   }
                 ],
                 "usage" => %{
                   "prompt_tokens" => 12,
                   "completion_tokens" => 6,
                   "total_tokens" => 18
                 }
               })
           )}
      end
    end)

    models =
      Models.house_models(
        anthropic_http_options: [adapter: Transport],
        openrouter_http_options: [adapter: Transport]
      )

    model = models[:model]
    assert %ExAgent.Models.Fallback{} = model
    assert Models.live?(model)
    assert Dragonex.GameAI.RunPolicy.retry(model) == model

    assert Models.request_settings(model, [max_tokens: 256, temperature: 0.7, top_p: 0.9], nil) ==
             [max_tokens: 256]

    agent = ExAgent.new(model: model, instructions: "Narra breve.")
    assert {:ok, result} = ExAgent.run(agent, "¿Qué se ve?")
    assert result.output == "La antorcha sigue ardiendo."

    # Exactly 1 attempt per exhausted/missing tier — zero wasted retries on 400/404.
    assert_received {:attempt, "api.anthropic.com", "claude-haiku-5-5"}
    refute_received {:attempt, "api.anthropic.com", "claude-haiku-5-5"}
    assert_received {:attempt, "openrouter.ai", "meta/muse-ember-1.1:free"}
    assert_received {:attempt, "openrouter.ai", "meta/muse-ember-1.1"}
    assert_received {:attempt, "openrouter.ai", "meta/muse-ember"}
  end

  test "house_models continues an existing Haiku conversation on Muse Ember free after credits run out" do
    Enum.each(@env, &System.delete_env/1)
    System.put_env("ANTHROPIC_API_KEY", "ant-synthetic")
    System.put_env("OPENROUTER_API_KEY", "or-synthetic")

    counter = start_supervised!({Agent, fn -> 0 end})
    owner = self()

    Application.put_env(:dragonex, :anthropic_http_fixture, fn request ->
      body = Jason.decode!(IO.iodata_to_binary(request.body))
      n = Agent.get_and_update(counter, &{&1, &1 + 1})
      send(owner, {:turn_attempt, n, body["model"]})

      case {n, body["model"]} do
        {0, "claude-haiku-5-5"} ->
          {request,
           Req.Response.new(
             status: 200,
             headers: [{"content-type", "application/json"}],
             body:
               Jason.encode!(%{
                 "id" => "msg_turn1",
                 "type" => "message",
                 "role" => "assistant",
                 "model" => "claude-haiku-5-5",
                 "content" => [%{"type" => "text", "text" => "El puente cruje bajo la lluvia."}],
                 "stop_reason" => "end_turn",
                 "usage" => %{"input_tokens" => 15, "output_tokens" => 8}
               })
           )}

        {_, "claude-haiku-5-5"} ->
          {request,
           Req.Response.new(
             status: 400,
             headers: [{"content-type", "application/json"}],
             body:
               Jason.encode!(%{
                 "type" => "error",
                 "error" => %{
                   "type" => "invalid_request_error",
                   "message" => "Your credit balance is too low to access the Anthropic API."
                 }
               })
           )}

        {_, "meta/muse-ember-1.1:free"} ->
          {request,
           Req.Response.new(
             status: 200,
             headers: [{"content-type", "application/json"}],
             body:
               Jason.encode!(%{
                 "id" => "chatcmpl-free-2",
                 "model" => "meta/muse-ember-1.1:free",
                 "choices" => [
                   %{
                     "index" => 0,
                     "message" => %{
                       "role" => "assistant",
                       "content" => "Avanzas con paso firme al otro lado."
                     },
                     "finish_reason" => "stop"
                   }
                 ],
                 "usage" => %{
                   "prompt_tokens" => 30,
                   "completion_tokens" => 9,
                   "total_tokens" => 39
                 }
               })
           )}
      end
    end)

    [model: model, summarizer: _, turnmaster_model: _] =
      Models.house_models(
        anthropic_http_options: [adapter: Transport],
        openrouter_http_options: [adapter: Transport]
      )

    agent = ExAgent.new(model: model, instructions: "Narra breve.")
    assert {:ok, turn1} = ExAgent.run(agent, "Miro el puente.")
    assert turn1.output == "El puente cruje bajo la lluvia."

    assert {:ok, turn2} =
             ExAgent.run(agent, "Cruzo el puente.", message_history: turn1.messages)

    assert turn2.output == "Avanzas con paso firme al otro lado."
    assert_received {:turn_attempt, 0, "claude-haiku-5-5"}
    assert_received {:turn_attempt, 1, "claude-haiku-5-5"}
    assert_received {:turn_attempt, 2, "meta/muse-ember-1.1:free"}
  end
end
