defmodule Dragonex.RollLog do
  @moduledoc """
  Collects structured, per-group roll records during a single beat so that every
  die roll reaches the timeline with WHO rolled, WHY, the actual dice, the total,
  what it was contested against, and whether it was effective (hit/miss/crit,
  save/fail, …).

  The unit of logging is a **roll group** — e.g. one attack's d20, one weapon's
  damage dice, one saving throw, one ability check. A group is opened with a
  reason and closed with the computed outcome; everything rolled in between (one
  d20, or 2d6, or 2d20 under advantage) is attached to it.

  ## Why an Agent (and per-group ids)

  Tools do NOT run in the beat Task's process: `ExAgent.Server` runs each agent
  turn in its own supervised Task, and `ExAgent` executes function tools in
  **parallel** (`Task.async_stream`). So:

    * a process dictionary is useless — the writer and the reader are different
      processes, and the entries could never come back;
    * a single "current group" slot would corrupt under concurrent tools.

  The recorder is therefore a short-lived `Agent` (one per beat) addressed by
  pid, and each open group gets a unique id with its own recording roller that
  writes only to that group. `Dragonex.Rules.Combat` stays pure — it keeps
  taking a plain `(sides -> value)` roller; the `Dragonex.Actions` layer is what
  knows the semantics (attack vs damage vs save …) and opens/closes groups.

  When no recorder is wired in (plain unit tests), `open/5` degrades to a
  pass-through of the fallback roller, so `Actions` code is uniform and tests
  stay unchanged.
  """

  @type die :: {pos_integer(), pos_integer()}

  @type entry :: %{
          optional(:raw_total) => number(),
          optional(:hp) => [[String.t() | integer()]],
          who: String.t() | nil,
          kind: atom(),
          reason: String.t(),
          dice: [die()],
          total: number() | nil,
          against: term() | nil,
          outcome: atom() | nil
        }

  defstruct base: nil, recorder: nil, execution: nil, manual: nil, actor: nil

  @type manual_fn ::
          (String.t(), atom(), String.t(), [pos_integer()] -> {:ok, [pos_integer()]} | :auto)

  @type t :: %__MODULE__{
          base: (pos_integer() -> pos_integer()) | nil,
          recorder: pid() | nil,
          execution: reference() | nil,
          manual: manual_fn() | nil,
          actor: String.t() | nil
        }

  @doc """
  Start a per-beat recorder. Link it to the caller (the beat Task) so it dies
  with it. Optional `:on_close` callback is invoked with each finalized entry —
  used for standalone groups. `for_tool/2` defers a tool execution's groups
  until Game has saved them with its effect or successful result.
  """
  @spec start(keyword()) :: Agent.on_start()
  def start(opts \\ []) do
    Agent.start_link(fn ->
      %{groups: %{}, entries: [], deferred: %{}, on_close: Keyword.get(opts, :on_close)}
    end)
  end

  @doc "All closed groups this beat, in the order they were closed."
  @spec entries(pid()) :: [entry()]
  def entries(recorder), do: Agent.get(recorder, & &1.entries)

  @doc """
  Remember that the engine rejected a tool call this beat. A manual player's
  declaration that ends without dice but with a rejection still owes the
  player a visible explanation (see `Dragonex.Events.consequence/4`).
  """
  def note_rejection(%{__struct__: __MODULE__, recorder: recorder}, tool, message)
      when is_pid(recorder) do
    Agent.update(recorder, fn state ->
      Map.update(state, :rejections, [{tool, message}], &(&1 ++ [{tool, message}]))
    end)
  catch
    :exit, _ -> :ok
  end

  def note_rejection(_log, _tool, _message), do: :ok

  @doc """
  Remember that a tool result committed before a retry was replayed this
  beat. Its dice were rolled (and shown) by the failed attempt, so this
  attempt's log holds no entries for them; `Dragonex.Events.consequence/4`
  still owes the player the account (r11 B-4).
  """
  def note_replay(%{__struct__: __MODULE__, recorder: recorder}, tool) when is_pid(recorder) do
    Agent.update(recorder, fn state ->
      Map.update(state, :replays, [tool], &(&1 ++ [tool]))
    end)
  catch
    :exit, _ -> :ok
  end

  def note_replay(_log, _tool), do: :ok

  @doc """
  Remember that a tool call was accepted this beat. A cantrip with no dice
  (Mage Hand, Light) leaves no entry, yet the engine did cast it: its
  narration is not an AI PC acting on its own (r13 A #65, F #25).
  """
  def note_success(%{__struct__: __MODULE__, recorder: recorder}, tool) when is_pid(recorder) do
    Agent.update(recorder, fn state ->
      Map.update(state, :successes, [tool], &(&1 ++ [tool]))
    end)
  catch
    :exit, _ -> :ok
  end

  def note_success(_log, _tool), do: :ok

  @doc """
  r14 D: a speech that only restated earlier narration is sent back once per
  beat. Returns `true` the first time (the caller rejects), `false` after.
  """
  def first_echo?(%{__struct__: __MODULE__, recorder: recorder}) when is_pid(recorder) do
    Agent.get_and_update(recorder, fn state ->
      {not Map.get(state, :echo_retry, false), Map.put(state, :echo_retry, true)}
    end)
  catch
    :exit, _ -> false
  end

  def first_echo?(_log), do: false

  @doc "True the first time `key` is asked for in this beat, `false` after."
  def first?(%{__struct__: __MODULE__, recorder: recorder}, key) when is_pid(recorder) do
    Agent.get_and_update(recorder, fn state ->
      seen = Map.get(state, :once, MapSet.new())
      {not MapSet.member?(seen, key), Map.put(state, :once, MapSet.put(seen, key))}
    end)
  catch
    :exit, _ -> false
  end

  def first?(_log, _key), do: false

  @doc "Tools accepted this beat, oldest first."
  def successes(recorder) when is_pid(recorder),
    do: Agent.get(recorder, &Map.get(&1, :successes, []))

  @doc "Tools whose committed results were replayed this beat, oldest first."
  def replays(recorder) when is_pid(recorder),
    do: Agent.get(recorder, &Map.get(&1, :replays, []))

  @doc "Engine rejections noted this beat, oldest first."
  def rejections(recorder) when is_pid(recorder),
    do: Agent.get(recorder, &Map.get(&1, :rejections, []))

  @doc "Buffer this tool's groups until Game commits their effect or successful result."
  def for_tool(nil, _execution), do: nil

  def for_tool(%{__struct__: __MODULE__} = log, execution),
    do: Map.put(log, :execution, execution)

  @doc "Closed groups awaiting this execution's durable commit."
  def pending(%__MODULE__{recorder: recorder, execution: execution})
      when is_reference(execution),
      do: Agent.get(recorder, &Map.get(Map.get(&1, :deferred, %{}), execution, []))

  def pending(_log), do: []

  @doc "Remove only the committed prefix, preserving any later groups."
  def acknowledge(%__MODULE__{recorder: recorder, execution: execution}, entries)
      when is_reference(execution) do
    Agent.update(recorder, fn state ->
      pending = Map.get(state, :deferred, %{})
      remaining = Enum.drop(Map.get(pending, execution, []), length(entries))

      deferred =
        if remaining == [],
          do: Map.delete(pending, execution),
          else: Map.put(pending, execution, remaining)

      Map.put(state, :deferred, deferred)
    end)
  catch
    :exit, _ -> :ok
  end

  def acknowledge(_log, _entries), do: :ok

  @doc """
  Attach the hit points a tool left behind to its last roll, as
  `hp: [[name, hp, max_hp]]` for every creature whose HP changed. The
  chronicle then reads "goblin queda a 3/7 PG" under the damage that caused it,
  without each roll site having to know who it ends up hitting.
  """
  def with_hp_changes([], _before, _after), do: []

  def with_hp_changes(entries, %{characters: was}, %{characters: now})
      when is_map(was) and is_map(now) do
    changes =
      for {name, c} <- Enum.sort_by(now, &elem(&1, 0)),
          b = was[name],
          b != nil and b.hp != c.hp,
          do: [name, c.hp, c.max_hp]

    if changes == [], do: entries, else: List.update_at(entries, -1, &Map.put(&1, :hp, changes))
  end

  def with_hp_changes(entries, _before, _after), do: entries

  @doc "Stop the recorder (called when the beat finishes)."
  def stop(recorder), do: Agent.stop(recorder)

  @doc """
  Open a roll group and return `{roller, closer}`:

    * `roller` — a `(sides -> value)` bound to THIS group; pass it to
      `Rules.Combat` / `Dice`. Each die it rolls is recorded here.
    * `closer` — `close.(opts)` finalizes the group with `:total`, optional
      `:raw_total` before a damage minimum, `:against`
      and `:outcome`, appending it to the log.

  Pass `nil` for `log` (no recorder) and a fallback roller to get uniform,
  no-op logging — useful for unit tests and any path that doesn't care.
  """
  @spec open(
          t() | nil,
          (pos_integer() -> pos_integer()),
          String.t() | nil,
          atom(),
          String.t(),
          keyword()
        ) ::
          {(pos_integer() -> pos_integer()), (keyword() -> entry() | nil)}
  def open(log, fallback_roller, who, kind, reason, opts \\ [])

  def open(nil, fallback_roller, _who, _kind, _reason, _opts),
    do: {fallback_roller, fn _opts -> nil end}

  def open(
        %__MODULE__{base: base, recorder: rec, manual: manual, actor: default_actor} = log,
        _fallback,
        who,
        kind,
        reason,
        opts
      ) do
    id = System.unique_integer([:positive])
    execution = Map.get(log, :execution)
    planned_dice = Keyword.get(opts, :dice, [])
    roller_owner = who || default_actor

    manual_queue =
      if is_function(manual, 4) and is_binary(roller_owner) and is_list(planned_dice) and
           planned_dice != [] do
        case manual.(roller_owner, kind, reason, planned_dice) do
          {:ok, values} when is_list(values) and length(values) == length(planned_dice) ->
            Enum.zip(planned_dice, values)

          _ ->
            []
        end
      else
        []
      end

    :ok =
      Agent.update(rec, fn s ->
        put_in(s.groups[id], %{
          who: who,
          kind: kind,
          reason: reason,
          dice: [],
          queue: manual_queue,
          execution: execution
        })
      end)

    roller = fn sides ->
      queued =
        try do
          Agent.get_and_update(rec, fn s ->
            case get_in(s.groups, [id, :queue]) do
              [{^sides, val} | rest] ->
                {{:hit, val}, put_in(s.groups[id].queue, rest)}

              _ ->
                {:miss, s}
            end
          end)
        catch
          :exit, _ -> :miss
        end

      value =
        case queued do
          {:hit, val} -> val
          :miss -> base.(sides)
        end

      try do
        Agent.update(rec, fn s -> update_in(s.groups[id].dice, &(&1 ++ [{sides, value}])) end)
      catch
        :exit, _ -> :ok
      end

      value
    end

    closer = fn close_opts -> close_group(rec, id, close_opts) end
    {roller, closer}
  end

  @doc "Finalize a group's closer with `:total` / `:against` / `:outcome` and optional `:raw_total`."
  @spec close((keyword() -> entry() | nil), keyword()) :: entry() | nil
  def close(closer, opts) when is_function(closer, 1), do: closer.(opts)

  defp normalize_against({:ac, n}), do: ["ac", n]
  defp normalize_against({:dc, n}), do: ["dc", n]
  defp normalize_against(other), do: other

  defp close_group(rec, id, opts) do
    {entry, on_close} =
      Agent.get_and_update(rec, fn s ->
        case get_in(s.groups, [id]) do
          nil ->
            {{nil, nil}, s}

          g ->
            extra = opts |> Enum.into(%{}) |> Map.take([:total, :raw_total, :against, :outcome])

            # Store a JSON-safe entry (the timeline persists it as jsonb): dice as
            # [[sides, value]] and `against` as ["ac"|"dc", n] — no tuples.
            entry = %{
              who: g.who,
              kind: g.kind,
              reason: g.reason,
              dice: Enum.map(g.dice, fn {s, v} -> [s, v] end),
              total: extra[:total],
              against: normalize_against(extra[:against]),
              outcome: extra[:outcome]
            }

            entry = Map.merge(entry, Map.take(extra, [:raw_total]))

            next = %{s | groups: Map.delete(s.groups, id), entries: s.entries ++ [entry]}

            execution = Map.get(g, :execution)

            if is_reference(execution) do
              deferred =
                Map.update(Map.get(next, :deferred, %{}), execution, [entry], &(&1 ++ [entry]))

              next = Map.put(next, :deferred, deferred)

              {{entry, nil}, next}
            else
              {{entry, s.on_close}, next}
            end
        end
      end)

    # Persist/broadcast AFTER leaving the Agent so a slow Postgres write does
    # not serialize every concurrent roll on the recorder.
    if entry && on_close, do: safe_call(on_close, entry)
    entry
  end

  defp safe_call(fun, entry) when is_function(fun, 1) do
    fun.(entry)
  rescue
    _ -> :ok
  catch
    _, _ -> :ok
  end
end
