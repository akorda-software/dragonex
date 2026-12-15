defmodule Dragonex.Game.ManualDice do
  @moduledoc """
  Runtime-only manual dice coordination inside the `Dragonex.Game` GenServer.

  When a human player turns on Manual (Cubilete) mode from their LiveView,
  their LiveView process registers itself here and is monitored. Whenever a
  beat Task opens a roll group belonging to that player's character, the Task
  calls `Game.request_manual_roll/5`:

    * If the player is not registered in manual mode (or is currently on AI
      auto-play, or disconnected), `Game` replies `:auto` immediately.
    * Otherwise `Game` does NOT block: it sends `{:manual_roll_request, ...}`
      to that player's LiveView, arms a safety timer, and holds the caller's
      `GenServer.from()` until the player shakes and pours the cubilete (or
      cancels / disconnects / times out).
    * In 3D mode with standard polyhedral dice (`d4/d6/d8/d10/d12/d20`), the
      browser runs genuine Rapier physics (`authoritative: false`) and submits
      the landed faces; `Game` validates count and bounds before delivering
      them back to the waiting rule action.
    * In 2D mode (or non-standard dice), the browser still lets the player
      shake and pour the 2D cubilete before revealing the server-rolled values.
    * Disconnects (`:DOWN`), mode toggles, auto-play activation, cancellations
      and safety timeouts always resolve with server RNG fallback values so
      the table can never wedge.
  """

  alias Dragonex.Game.Participants

  @physical_sides [4, 6, 8, 10, 12, 20]
  @default_timeout_ms 45_000
  @max_manual_dice 30

  @doc "Register or unregister a connected LiveView as a manual roller for `participant`."
  def register(state, participant, enabled?, engine, lv_pid)
      when is_binary(participant) and is_pid(lv_pid) do
    if Participants.human?(state, participant) do
      do_register(state, participant, enabled? == true, normalize_engine(engine), lv_pid)
    else
      state
    end
  end

  def register(state, _participant, _enabled?, _engine, _lv_pid), do: state

  defp do_register(state, participant, false, _engine, lv_pid) do
    case Map.get(Map.get(state, :manual_rollers, %{}), participant) do
      %{pid: ^lv_pid} ->
        state
        |> drop_roller(participant)
        |> cancel_for_participant(participant)

      %{pid: other_pid} ->
        if Process.alive?(other_pid) do
          state
        else
          state
          |> drop_roller(participant)
          |> cancel_for_participant(participant)
        end

      nil ->
        state
    end
  end

  defp do_register(state, participant, true, engine, lv_pid) do
    rollers = Map.get(state, :manual_rollers, %{})

    ref =
      case Map.get(rollers, participant) do
        %{pid: ^lv_pid, ref: existing_ref} ->
          existing_ref

        %{ref: old_ref} ->
          Process.demonitor(old_ref, [:flush])
          Process.monitor(lv_pid)

        nil ->
          Process.monitor(lv_pid)
      end

    updated = Map.put(rollers, participant, %{pid: lv_pid, ref: ref, engine: engine})
    %{state | manual_rollers: updated}
  end

  @doc "Clean up when a monitored LiveView disconnects."
  def handle_down(state, ref, pid) do
    rollers = Map.get(state, :manual_rollers, %{})

    matching =
      for {name, %{ref: r, pid: p}} <- rollers, r == ref or p == pid, do: name

    if matching == [] do
      {:ignore, state}
    else
      state =
        Enum.reduce(matching, state, fn name, acc ->
          acc
          |> drop_roller(name)
          |> cancel_for_participant(name)
        end)

      {:handled, state}
    end
  end

  @doc "True when at least one active non-autoplay human player is using manual dice."
  def active?(state) do
    rollers = Map.get(state, :manual_rollers, %{})

    Enum.any?(rollers, fn {name, %{pid: pid}} ->
      Process.alive?(pid) and Participants.human?(state, name) and
        not Participants.ai_pc?(state, name)
    end)
  end

  @doc "Handle a beat Task's request for manual dice values."
  def request(state, from, who, kind, reason, dice_sides) do
    rollers = Map.get(state, :manual_rollers, %{})
    entry = if is_binary(who), do: Map.get(rollers, who), else: nil

    cond do
      is_nil(entry) ->
        {:reply, :auto, state}

      not Process.alive?(entry.pid) ->
        {:reply, :auto, drop_roller(state, who)}

      Participants.ai_pc?(state, who) ->
        {:reply, :auto, state}

      not valid_dice_sides?(dice_sides) ->
        {:reply, :auto, state}

      true ->
        base_roller = state.roller || (&Dragonex.Dice.roll/1)
        fallback_values = Enum.map(dice_sides, base_roller)
        physical_3d? = entry.engine == "3d" and Enum.all?(dice_sides, &(&1 in @physical_sides))
        request_id = Base.encode16(:crypto.strong_rand_bytes(6), case: :lower)
        timeout_ms = Map.get(state, :manual_roll_timeout_ms) || @default_timeout_ms
        timer_ref = Process.send_after(self(), {:manual_roll_timeout, request_id}, timeout_ms)

        payload = %{
          request_id: request_id,
          who: who,
          kind: kind,
          reason: reason,
          dice: dice_sides,
          engine: entry.engine,
          physical_3d: physical_3d?,
          # In true 3D physical mode (`authoritative: false`), Rapier physics
          # decides the real faces and ignores these values, while keeping the
          # server fallback intact in case WebGL degrades to the 2D renderer.
          values: fallback_values
        }

        send(entry.pid, {:manual_roll_request, state.game_id, payload})

        pending =
          Map.put(Map.get(state, :pending_manual_rolls, %{}), request_id, %{
            from: from,
            who: who,
            lv_pid: entry.pid,
            dice: dice_sides,
            physical_3d: physical_3d?,
            fallback_values: fallback_values,
            timer_ref: timer_ref
          })

        {:noreply, %{state | pending_manual_rolls: pending}}
    end
  end

  @doc "Deliver the player's thrown dice values (or 2D settle confirmation) back to the waiting beat."
  def submit(state, request_id, values, caller_pid) do
    pending_map = Map.get(state, :pending_manual_rolls, %{})

    case Map.get(pending_map, request_id) do
      %{lv_pid: ^caller_pid} = pending ->
        resolved =
          if pending.physical_3d and valid_values?(values, pending.dice),
            do: values,
            else: pending.fallback_values

        {:reply, :ok, finish_pending(state, request_id, pending, resolved)}

      _ ->
        {:reply, {:error, :stale}, state}
    end
  end

  @doc "Cancel a pending manual roll (skip/dismiss) and fall back immediately to server RNG."
  def cancel(state, request_id, caller_pid) do
    pending_map = Map.get(state, :pending_manual_rolls, %{})

    case Map.get(pending_map, request_id) do
      %{lv_pid: ^caller_pid} = pending ->
        {:reply, :ok, finish_pending(state, request_id, pending, pending.fallback_values)}

      _ ->
        {:reply, :ok, state}
    end
  end

  @doc "Safety timeout fired for a pending manual roll."
  def timeout(state, request_id) do
    pending_map = Map.get(state, :pending_manual_rolls, %{})

    case Map.get(pending_map, request_id) do
      nil -> state
      pending -> finish_pending(state, request_id, pending, pending.fallback_values)
    end
  end

  @doc "Resolve every pending manual roll belonging to `participant` with fallback RNG."
  def cancel_for_participant(state, participant) do
    pending_map = Map.get(state, :pending_manual_rolls, %{})

    Enum.reduce(pending_map, state, fn
      {id, %{who: ^participant} = pending}, acc ->
        finish_pending(acc, id, pending, pending.fallback_values)

      _, acc ->
        acc
    end)
  end

  @doc "Resolve every pending manual roll at the table with fallback RNG (pause/shutdown)."
  def cancel_all(state) do
    pending_map = Map.get(state, :pending_manual_rolls, %{})

    Enum.reduce(pending_map, state, fn {id, pending}, acc ->
      finish_pending(acc, id, pending, pending.fallback_values)
    end)
  end

  @doc "Validate that submitted physical values match the requested dice count and face bounds."
  def valid_values?(values, dice_sides) when is_list(values) and is_list(dice_sides) do
    length(values) == length(dice_sides) and
      Enum.all?(Enum.zip(values, dice_sides), fn {val, sides} ->
        is_integer(val) and val >= 1 and val <= sides
      end)
  end

  def valid_values?(_, _), do: false

  defp finish_pending(state, request_id, pending, values) do
    if pending.timer_ref, do: Process.cancel_timer(pending.timer_ref)
    GenServer.reply(pending.from, {:ok, values})
    %{state | pending_manual_rolls: Map.delete(state.pending_manual_rolls, request_id)}
  end

  defp drop_roller(state, participant) do
    rollers = Map.get(state, :manual_rollers, %{})

    case Map.pop(rollers, participant) do
      {%{ref: ref}, rest} ->
        Process.demonitor(ref, [:flush])
        %{state | manual_rollers: rest}

      {nil, _} ->
        state
    end
  end

  defp valid_dice_sides?(sides) when is_list(sides) do
    sides != [] and length(sides) <= @max_manual_dice and
      Enum.all?(sides, &(is_integer(&1) and &1 >= 2 and &1 <= 1000))
  end

  defp valid_dice_sides?(_), do: false

  defp normalize_engine("3d"), do: "3d"
  defp normalize_engine(_), do: "2d"
end
