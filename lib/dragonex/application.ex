defmodule Dragonex.Application do
  @moduledoc false

  use Application

  @impl true
  def start(_type, _args) do
    children = [
      Dragonex.Repo,
      Dragonex.RateLimiter,
      {Phoenix.PubSub, name: Dragonex.PubSub},
      {Registry, keys: :unique, name: Dragonex.Game.Registry},
      {Registry, keys: :unique, name: Dragonex.Game.SupervisorRegistry},
      {Registry, keys: :duplicate, name: Dragonex.GameAI.RequestRegistry},
      {Dragonex.Game.Supervisor, []},
      DragonexWeb.Endpoint
    ]

    opts = [strategy: :one_for_one, name: Dragonex.Supervisor]

    with {:ok, supervisor} <- Supervisor.start_link(children, opts) do
      :ok = Dragonex.GameAI.Telemetry.attach()
      {:ok, supervisor}
    end
  end

  @impl true
  def stop(_state), do: :telemetry.detach(Dragonex.GameAI.Telemetry)
end
