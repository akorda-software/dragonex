defmodule Dragonex.GameAI.HouseBudget do
  @moduledoc """
  Reserve house credit for each physical model attempt. One receipt counts
  toward the table's lifetime allowance and its owner's UTC day. Amounts in
  the ledger use exAgent's integer millionths of a cent. An unpriced attempt
  keeps its reservation, including after a crash.
  """
  @behaviour ExAgent.UsageLimits.Budget.Adapter
  alias Dragonex.{GameAI.RunPolicy, Repo}
  alias ExAgent.UsageLimits.Budget

  @unavailable {:error, {:accounting_unavailable, "cost", :budget_unavailable}}

  def for_game(game) do
    handle = %{
      game: game.id,
      user: game.user_id,
      table_limit: RunPolicy.env("DRAGONEX_HOUSE_TABLE_CENTS", 500) * 1_000_000,
      daily_limit: RunPolicy.env("DRAGONEX_HOUSE_USER_DAILY_CENTS", 200) * 1_000_000
    }

    Budget.new(
      adapter: {__MODULE__, handle},
      reservation_cents: max(1, RunPolicy.env("DRAGONEX_HOUSE_REQUEST_CENTS", 5))
    )
  end

  @impl true
  def reserve(h, %{id: id, amount: amount}, timeout) do
    opts = [timeout: timeout]

    # All writers acquire the user's lock first, including across tables.
    case Repo.transact(
           fn ->
             with :ok <- lock("user", h.user, opts),
                  :ok <- lock("game", h.game, opts),
                  {:ok, %{rows: [[table, daily, day]]}} <-
                    Repo.query(
                      """
                      SELECT (SELECT coalesce(sum(amount), 0)::bigint FROM house_ai_charges WHERE game_id = $1),
                             (SELECT coalesce(sum(amount), 0)::bigint FROM house_ai_charges
                              WHERE user_id = $2 AND day = (now() AT TIME ZONE 'UTC')::date),
                             (now() AT TIME ZONE 'UTC')::date
                      """,
                      [h.game, h.user],
                      opts
                    ) do
               if table + amount <= h.table_limit and
                    (is_nil(h.user) or daily + amount <= h.daily_limit) do
                 Repo.query(
                   "INSERT INTO house_ai_charges (id, game_id, user_id, day, amount) VALUES ($1,$2,$3,$4,$5)",
                   [id, h.game, h.user, day, amount],
                   opts
                 )
               else
                 {:error, :denied}
               end
             end
           end,
           opts
         ) do
      {:ok, _} -> :ok
      {:error, :denied} -> {:deny, :unknown}
      _ -> @unavailable
    end
  end

  defp lock(_scope, nil, _opts), do: :ok

  defp lock(scope, id, opts) do
    case Repo.query(
           "SELECT pg_advisory_xact_lock(hashtextextended($1, 0))",
           ["dragonex-house-#{scope}-#{id}"],
           opts
         ) do
      {:ok, _} -> :ok
      error -> error
    end
  end

  @impl true
  def settle(h, id, :unused, timeout), do: settle(h, id, {:priced, 0}, timeout)

  def settle(h, id, {kind, amount}, timeout) do
    closed = kind == :priced

    case Repo.query(
           """
           UPDATE house_ai_charges
           SET amount = CASE WHEN $4 THEN $3 ELSE greatest(amount, $3) END, settled = $4
           WHERE game_id = $1 AND id = $2 AND (NOT settled OR ($4 AND amount = $3))
           """,
           [h.game, id, amount, closed],
           timeout: timeout
         ) do
      {:ok, %{num_rows: 1}} ->
        :ok

      {:ok, %{num_rows: 0}} ->
        case Repo.query(
               "SELECT id FROM house_ai_charges WHERE game_id = $1 AND id = $2",
               [h.game, id],
               timeout: timeout
             ) do
          {:ok, %{num_rows: 0}} -> {:error, :budget_reservation_not_found}
          {:ok, _} -> {:error, :budget_settlement_conflict}
          _ -> {:error, :result_unconfirmed}
        end

      _ ->
        {:error, :result_unconfirmed}
    end
  end
end
