defmodule Dragonex.Game.StableRecovery do
  @moduledoc """
  When the engine moves the clock for a stable, unconscious PC whose DM
  ignored the advance order. A human PC cannot play at all, so the second DM
  turn forces it; a companion's recovery is forced on the third (r13 F: a
  stable companion lay at 0 HP for ~150 events with the clock at 12 s).
  """

  @type who :: :human | :companion | nil
  @type nudged :: {String.t(), pos_integer()} | nil

  @doc "The next step for this DM turn given the previous nudge state."
  @spec step(nudged | term(), who, {String.t(), pos_integer()} | nil) ::
          {:force, String.t(), pos_integer()} | {:wait, nudged} | :clear
  def step(nudged, who, {name, seconds}) when who in [:human, :companion] do
    nudges =
      case nudged do
        {^name, n} when is_integer(n) -> n + 1
        _ -> 1
      end

    if nudges >= threshold(who), do: {:force, name, seconds}, else: {:wait, {name, nudges}}
  end

  def step(_nudged, _who, _recovery), do: :clear

  @doc "DM turns before the engine forces the recovery."
  @spec threshold(:human | :companion) :: pos_integer()
  def threshold(:human), do: 2
  def threshold(:companion), do: 3
end
