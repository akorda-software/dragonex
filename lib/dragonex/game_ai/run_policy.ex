defmodule Dragonex.GameAI.RunPolicy do
  @moduledoc "Model request policy shared by table agents."
  use Gettext, backend: Dragonex.Gettext
  alias ExAgent.{Models.Fallback, UsageLimits}

  def new(model, role, opts, agent_opts) do
    steps = Keyword.get_lazy(opts, :max_steps, fn -> steps(role) end)
    game = opts[:game]
    name = if game, do: "dragonex/#{game.id}/#{role}", else: Atom.to_string(role)

    budget =
      if game && Dragonex.Models.live?(model) && !is_struct(model, Dragonex.GameAI.OwnKeyModel),
        do: Dragonex.GameAI.HouseBudget.for_game(game)

    model = if Dragonex.Models.live?(model), do: retry(model), else: model

    agent_opts
    |> Keyword.merge(
      model: model,
      name: name,
      spend_budget: budget,
      max_steps: steps,
      usage_limits: %UsageLimits{request_limit: steps}
    )
    |> Keyword.update(:capabilities, [], fn caps ->
      if role in [:dm, :pc] do
        caps ++ [UsageLimits.WrapUp.new(remaining_ms: 5_000, instruction: brevity())]
      else
        caps
      end
    end)
    |> ExAgent.new()
  end

  def retry(%Fallback{} = model), do: model
  def retry(model), do: Fallback.new(models: [model], max_retries: 1)

  def deadline(role) do
    default = if role == :turnmaster, do: 30_000, else: 90_000
    System.monotonic_time(:millisecond) + env("DRAGONEX_#{env_role(role)}_DEADLINE_MS", default)
  end

  defp steps(role) when role in [:scene, :summary], do: 2

  defp steps(role),
    do: env("DRAGONEX_#{env_role(role)}_MAX_STEPS", if(role == :turnmaster, do: 3, else: 12))

  defp env_role(role), do: role |> Atom.to_string() |> String.upcase()

  defp brevity do
    dgettext(
      "prompts",
      "Añade solo una consecuencia o respuesta nueva, en una o dos frases, y conserva los datos reales de las herramientas."
    )
  end

  def env(key, default) do
    case System.get_env(key) do
      nil ->
        default

      value ->
        case Integer.parse(value) do
          {n, ""} when n >= 0 -> n
          _ -> raise ArgumentError, "expected a nonnegative integer for #{key}"
        end
    end
  end
end
