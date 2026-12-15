defmodule Dragonex.PendingFindingNoteTest do
  # r12 A, C, F: companions no longer invent what their checks find, but the
  # DM was never told to reveal it.
  use ExUnit.Case, async: true
  alias Dragonex.Game.Instructions
  alias Dragonex.I18n

  defp turn(actor), do: %{type: :turn, actor: actor, payload: %{}}

  defp check(actor, reason, outcome, total \\ 17),
    do: %{
      type: :dice,
      actor: actor,
      payload: %{
        "kind" => "check",
        "who" => actor,
        "reason" => reason,
        "outcome" => outcome,
        "total" => total
      }
    }

  defp companion?(name), do: name in ["Lyra", "Thane"]

  test "a companion's successful discovery check since the DM's turn is owed a reveal" do
    events = [
      turn("dm"),
      turn("Lyra"),
      check("Lyra", "chequeo de Arcano (INT)", "success"),
      turn("dm")
    ]

    note =
      I18n.with_locale(:es, fn -> Instructions.pending_finding_note(events, &companion?/1) end)

    assert note =~ "HALLAZGO PENDIENTE (Lyra: chequeo de Arcano (INT) 17)"
    assert note =~ "establish_fact"
  end

  test "failures, non-discovery skills, the human and older turns owe nothing" do
    for events <- [
          [turn("dm"), check("Lyra", "chequeo de Arcano (INT)", "failure")],
          [turn("dm"), check("Thane", "chequeo de Atletismo (FUE)", "success")],
          [turn("dm"), check("Vex", "chequeo de Percepción (SAB)", "success")],
          [check("Lyra", "chequeo de Arcano (INT)", "success"), turn("dm"), turn("Vex")]
        ] do
      assert Instructions.pending_finding_note(events, &companion?/1) == ""
    end
  end

  test "the human's successful discovery check gets its own reminder (r16 C-3)" do
    events = [
      turn("dm"),
      turn("Vex"),
      check("Vex", "chequeo de Investigación (INT)", "success", 24)
    ]

    note =
      I18n.with_locale(:es, fn ->
        Instructions.pending_finding_note(events, &companion?/1, &(&1 == "Vex"))
      end)

    assert note =~ "PRUEBA GANADA DEL JUGADOR (Vex: chequeo de Investigación (INT) 24)"
    refute note =~ "HALLAZGO PENDIENTE"
  end
end
