defmodule Dragonex.GameAI.Telemetry do
  @moduledoc """
  Content-free observations of game requests, physical attempts, tools and runs,
  plus the engine's own rejection texts (`rejection` rows), so a failed turn can
  be diagnosed without replaying it. Model-authored text is never stored here.
  """
  require Logger
  alias ExAgent.Message.Usage
  alias Dragonex.Repo

  @events [
    [:exagent, :model, :request, :stop],
    [:exagent, :model, :request, :exception],
    [:exagent, :model, :attempt, :stop],
    [:exagent, :tool, :stop],
    [:exagent, :run, :stop],
    [:exagent, :run, :exception]
  ]
  @tokens [:input_tokens, :output_tokens, :cache_read_tokens, :cache_write_tokens]

  def attach do
    :telemetry.attach_many(__MODULE__, @events, &__MODULE__.handle/4, nil)
  end

  def handle(event, measurements, %{agent: "dragonex/" <> name} = meta, _) do
    with [id, role] when role in ~w(dm pc turnmaster summary scene) <- String.split(name, "/"),
         {game_id, ""} when game_id > 0 <- Integer.parse(id) do
      {kind, fields} = project(event, measurements, meta)

      data =
        fields
        |> Map.put(
          :duration_us,
          System.convert_time_unit(measurements.duration, :native, :microsecond)
        )
        |> Map.reject(fn {_k, v} -> is_nil(v) end)

      Repo.insert_all(
        "ai_measurements",
        [%{game_id: game_id, run_id: meta.run_id, role: role, event: kind, data: data}],
        log: false
      )
    end
  rescue
    error -> Logger.warning("Game AI measurement unavailable (#{inspect(error.__struct__)})")
  catch
    :exit, _ -> :ok
  end

  def handle(_, _, _, _), do: :ok

  @max_rejection 400

  @doc """
  Record why the engine rejected a model step: a tool's rule message or a
  narration contract reason. Engine-authored text only; best effort.
  """
  def rejection(%{agent_name: "dragonex/" <> name, run_id: run_id}, tool, reason)
      when is_binary(run_id) do
    with [id, role] when role in ~w(dm pc turnmaster summary scene) <- String.split(name, "/"),
         {game_id, ""} when game_id > 0 <- Integer.parse(id) do
      data = %{tool: tool, reason: reason |> to_string() |> String.slice(0, @max_rejection)}

      Repo.insert_all(
        "ai_measurements",
        [%{game_id: game_id, run_id: run_id, role: role, event: "rejection", data: data}],
        log: false
      )
    end

    :ok
  rescue
    _ -> :ok
  catch
    :exit, _ -> :ok
  end

  def rejection(_, _, _), do: :ok

  defp project([:exagent, :model, :request, _], m, meta) do
    {"request",
     Map.merge(Map.take(m, @tokens), %{
       step: meta.step,
       request: meta.model_request_id,
       error: category(meta[:reason]),
       finish: meta[:finish_reason]
     })}
  end

  defp project([:exagent, :model, :attempt, :stop], _, meta) do
    {"attempt",
     %{
       status: meta.outcome,
       request: meta.model_request_id,
       http: meta[:http_status],
       cost_cents: meta[:cost_cents],
       subtotal_cents: meta[:cost_subtotal_cents]
     }}
  end

  defp project([:exagent, :tool, :stop], _, meta),
    do: {"tool", %{status: meta.status, tool: meta.tool_name}}

  defp project([:exagent, :run, _], _, meta) do
    {"run",
     Map.merge(cache(meta[:usage]), %{steps: meta[:steps], error: category(meta[:reason])})}
  end

  defp category(%{type: type}), do: type
  defp category(_), do: nil

  defp cache(%Usage{} = usage) do
    case Usage.cache_hit_ratio(usage) do
      {:ok, _ratio} ->
        read = usage.details["cache_read_input_tokens"] || usage.details["cached_tokens"]

        total =
          if usage.accounting["input_semantics"] == "exclusive_cache",
            do: usage.input_tokens + read + (usage.details["cache_creation_input_tokens"] || 0),
            else: usage.input_tokens

        %{cache_read: read, cache_input: total}

      :unknown ->
        %{}
    end
  end

  defp cache(_), do: %{}
end
