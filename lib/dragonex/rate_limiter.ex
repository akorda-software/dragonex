defmodule Dragonex.RateLimiter do
  @moduledoc """
  Per-node fixed-window limits. The supervised owner checks IP before email so
  a single blocked client cannot allocate unlimited buckets by rotating emails.
  Expiry uses monotonic time and idle buckets are periodically deleted.
  """
  use GenServer

  # {window in seconds, attempts per IP, attempts per normalized email}
  @limits %{
    register: {3600, 20, 6},
    login: {300, 60, 10},
    google_start: {300, 60, 10},
    google_callback: {300, 60, 10},
    google_identity: {300, 60, 10},
    key_check: {60, 60, 10},
    create_game: {60, 60, 10},
    game_action: {60, 240, 60},
    model_settings: {60, 120, 20}
  }

  def start_link(opts),
    do: GenServer.start_link(__MODULE__, opts, name: opts[:name] || __MODULE__)

  def check(action, ip, email, server \\ __MODULE__) do
    email_key =
      if is_binary(email) and byte_size(email) <= 1024 do
        :crypto.hash(:sha256, email |> String.trim() |> String.downcase())
      end

    GenServer.call(server, {:check, action, ip, email_key})
  end

  @impl true
  def init(opts) do
    table = :ets.new(__MODULE__, [:set, :private])
    :timer.send_interval(60_000, :expire)
    {:ok, {table, Keyword.get(opts, :clock, fn -> System.monotonic_time(:second) end)}}
  end

  @impl true
  def handle_call({:check, action, ip, email}, _, {table, clock} = state) do
    {window, ip_limit, email_limit} = Map.fetch!(@limits, action)
    now = clock.()

    result =
      with :ok <- take(table, {action, :ip, ip}, ip_limit, now, window) do
        if email, do: take(table, {action, :email, email}, email_limit, now, window), else: :ok
      end

    {:reply, result, state}
  end

  @impl true
  def handle_info(:expire, {table, clock} = state) do
    :ets.select_delete(table, [{{:_, :_, :"$1"}, [{:"=<", :"$1", clock.()}], [true]}])
    {:noreply, state}
  end

  defp take(table, key, limit, now, window) do
    case :ets.lookup(table, key) do
      [{_, count, expires}] when expires > now and count >= limit ->
        {:error, {:rate_limited, expires - now}}

      [{_, count, expires}] when expires > now ->
        :ets.insert(table, {key, count + 1, expires})
        :ok

      _ ->
        :ets.insert(table, {key, 1, now + window})
        :ok
    end
  end
end
