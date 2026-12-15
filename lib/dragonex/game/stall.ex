defmodule Dragonex.Game.Stall do
  @moduledoc """
  Exploration-stall bookkeeping for the `Game` server: how many DM turns in a
  row the World stayed the same, and whether a forced advance changed it.

  Pure functions over the server state's `stall_sig`, `stall_streak`,
  `advance_sig` and `advance_retry` fields.
  """

  # r8 audit: counting dice as progress hid 180-event loops of checks in
  # place, and counting events fired on the DM's second turn. Progress is a
  # change the table can see in the World.
  @stall_dm_turns 3

  @doc "Unchanged DM turns before the engine forces an advance."
  def dm_turns, do: @stall_dm_turns

  @doc """
  Record the World signature seen at the start of a DM turn.

  r10 C #41: until a table actor has had a turn (`opening?`), nothing can
  stall. r12: only a DM turn after a human declaration (`declared?`) counts,
  so the threshold is in declarations, not in DM beats. r11 C-3: when the DM turn after a forced advance finds the same
  World, the advance was an omen; the streak jumps to the threshold so it
  fires once more, flagged with `advance_retry`.
  """
  def track(state, sig, opening?, declared? \\ true) do
    streak =
      cond do
        sig != state.stall_sig -> 0
        opening? or not declared? -> state.stall_streak
        true -> state.stall_streak + 1
      end

    retry? = state.advance_sig != nil and sig == state.advance_sig and not opening?
    streak = if retry?, do: max(streak, @stall_dm_turns), else: streak

    %{state | stall_sig: sig, stall_streak: streak, advance_sig: nil, advance_retry: retry?}
  end

  @doc "Whether this DM turn must force an advance."
  def stalled?(state, phase), do: phase == :exploration and state.stall_streak >= @stall_dm_turns

  @doc """
  A forced advance fired: restart the count (at most one advance every
  `dm_turns/0` unchanged DM turns, r8) and remember the World it must change,
  unless this already was the retry.
  """
  def fired(state) do
    %{
      state
      | stall_streak: 0,
        advance_sig: if(state.advance_retry, do: nil, else: state.stall_sig),
        advance_retry: false
    }
  end

  @doc "This DM turn took another branch: a pending retry is dropped."
  def skipped(state), do: %{state | advance_retry: false}
end
