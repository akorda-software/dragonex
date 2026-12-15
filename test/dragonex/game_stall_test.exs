defmodule Dragonex.Game.StallTest do
  # r11 C-3: two of six forced advances were answered with omens and the
  # World did not change; the next one came three DM turns later.
  use ExUnit.Case, async: true
  alias Dragonex.Game.Stall
  alias Dragonex.Game.Instructions

  defp fresh, do: %{stall_sig: nil, stall_streak: 0, advance_sig: nil, advance_retry: false}

  defp stall(state, sig) do
    Enum.reduce(1..(Stall.dm_turns() + 1), state, fn _, s -> Stall.track(s, sig, false) end)
  end

  test "an unchanged World for the threshold of DM turns forces an advance" do
    state = stall(fresh(), :a)
    assert Stall.stalled?(state, :exploration)
    refute Stall.stalled?(state, :combat)
  end

  test "an advance that left the World unchanged fires once more, flagged as a retry" do
    state = fresh() |> stall(:a) |> Stall.fired()
    refute Stall.stalled?(state, :exploration)

    state = Stall.track(state, :a, false)
    assert state.advance_retry
    assert Stall.stalled?(state, :exploration)

    # The retry fires; a second unchanged turn waits for the normal count.
    state = state |> Stall.fired() |> Stall.track(:a, false)
    refute state.advance_retry
    refute Stall.stalled?(state, :exploration)
  end

  test "an advance that changed the World is not retried" do
    state = fresh() |> stall(:a) |> Stall.fired() |> Stall.track(:b, false)
    refute state.advance_retry
    refute Stall.stalled?(state, :exploration)
  end

  test "another branch on the retry turn drops the retry flag" do
    state = fresh() |> stall(:a) |> Stall.fired() |> Stall.track(:a, false) |> Stall.skipped()
    refute state.advance_retry
  end

  test "the retry note tells the DM an omen is not enough" do
    Dragonex.I18n.put_locale(:es)
    assert Instructions.dm_advance_retry_note() =~ "Un presagio no basta"
  end

  test "DM turns without a human declaration in between do not count (r12)" do
    state =
      Enum.reduce(1..6, fresh(), fn _, s -> Stall.track(s, :a, false, false) end)

    refute Stall.stalled?(state, :exploration)
    assert Stall.stalled?(stall(state, :a), :exploration)
  end
end
