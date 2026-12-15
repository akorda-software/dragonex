defmodule Dragonex.GameAI.Metrics do
  @moduledoc "Report persisted exAgent observations without mixing logical requests and physical attempts."
  import Ecto.Query
  alias Dragonex.Repo

  def for_game(id) do
    from(m in "ai_measurements", where: m.game_id == ^id, select: {m.event, m.run_id, m.data})
    |> Repo.all()
    |> Enum.group_by(&elem(&1, 0), fn {_, run_id, data} -> Map.put(data, "run_id", run_id) end)
    |> summarize()
  end

  defp summarize(groups) do
    requests = Map.get(groups, "request", [])
    runs = Map.get(groups, "run", [])
    attempts = Map.get(groups, "attempt", [])
    tools = Map.get(groups, "tool", [])

    last_steps =
      Enum.reduce(requests, %{}, fn request, by_run ->
        Map.update(by_run, request["run_id"], request["step"], &max(&1, request["step"]))
      end)

    steps = for run <- runs, do: run["steps"] || last_steps[run["run_id"]] || 0
    cached = sum(runs, "cache_read")
    input = sum(runs, "cache_input")

    %{
      requests: length(requests),
      tools: length(tools),
      runs: length(runs),
      steps: Enum.sum(steps),
      request_ms: Enum.map(requests, &(&1["duration_us"] / 1000)),
      tokens:
        Map.new(
          ~w(input_tokens output_tokens cache_read_tokens cache_write_tokens),
          &{&1, sum(requests, &1)}
        ),
      cache_ratio: if(input && input > 0, do: cached / input),
      cache_runs: Enum.count(runs, &is_number(&1["cache_input"])),
      cost_cents:
        sum(Enum.map(attempts, &%{"known" => &1["cost_cents"] || &1["subtotal_cents"]}), "known"),
      unpriced: Enum.count(attempts, &is_nil(&1["cost_cents"])),
      errors: Enum.frequencies(for %{"error" => error} <- runs, do: error),
      http_failures: Enum.frequencies(for %{"http" => http} <- attempts, http >= 400, do: http)
    }
  end

  defp sum(rows, key) do
    case for row <- rows, is_number(row[key]), do: row[key] do
      [] -> nil
      numbers -> Enum.sum(numbers)
    end
  end

  def format(m) do
    latency =
      case Enum.sort(m.request_ms) do
        [] -> "s/d"
        samples -> "#{Float.round(Enum.at(samples, ceil(length(samples) * 0.9) - 1), 1)} ms"
      end

    ratio = if m.cache_ratio, do: "#{Float.round(m.cache_ratio * 100, 1)}%", else: "s/d"
    cost = if m.cost_cents, do: "#{Float.round(m.cost_cents / 100, 5)} USD", else: "s/d"
    t = m.tokens

    """
      IA · #{m.requests} peticiones (p90 #{latency}) · #{m.tools} herramientas · #{m.steps || "s/d"} pasos observados en #{m.runs} ejecuciones
      tokens de entrada/salida #{t["input_tokens"] || "s/d"}/#{t["output_tokens"] || "s/d"} · caché leída/escrita #{t["cache_read_tokens"] || "s/d"}/#{t["cache_write_tokens"] || "s/d"}
      aciertos de caché #{ratio} (#{m.cache_runs}/#{m.runs} turnos medidos) · coste estimado conocido #{cost} (#{m.unpriced} intentos sin precio completo)
      errores por categoría #{inspect(m.errors)} · fallos HTTP #{inspect(m.http_failures)}
    """
  end
end
