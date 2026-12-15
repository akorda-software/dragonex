defmodule Dragonex.TableVoiceTest do
  @moduledoc """
  Narration stays inside the fiction (turn order and whose decision it is are
  the table's interface), and AI companions get the floor in exploration.
  """
  use ExUnit.Case, async: false
  alias Dragonex.{ExplorationTurns, I18n, Text}

  setup do
    on_exit(fn -> I18n.put_locale(:es) end)
  end

  test "actor narration drops turn and decision talk in both languages" do
    I18n.put_locale(:es)

    assert Text.scrub("Las hojas se agitan. La decisión sigue en tus manos.", "dm") ==
             "Las hojas se agitan."

    assert Text.scrub("El lobo gruñe. Ahora le toca a Lyra.", "dm") == "El lobo gruñe."

    assert Text.scrub("Surge el esqueleto. El combate ha comenzado.", "dm") ==
             "Surge el esqueleto."

    assert Text.scrub(
             "Vex puede rodear el molino cuando lo declare en su turno. La rata chilla.",
             "dm"
           ) ==
             "La rata chilla."

    # Dialogue keeps its words; engine notes (no actor) keep naming turns.
    assert Text.scrub("«Es tu turno de guardia», dice el sargento.", "dm") ==
             "«Es tu turno de guardia», dice el sargento."

    assert Text.scrub("El turno pasa a Thane.") == "El turno pasa a Thane."

    I18n.put_locale(:en)
    assert Text.scrub("The ferns stir. The turn now passes to Lyra.", "dm") == "The ferns stir."
    assert Text.scrub("It's Thane's turn. Mud everywhere.", "dm") == "Mud everywhere."
    assert Text.scrub("The decision is yours. Rain falls.", "dm") == "Rain falls."
  end

  test "a companion is due after two human turns with no AI turn, the longest silent first" do
    ctx = %{
      humans: ["Thane"],
      ai: ["Lyra", "Vex"],
      ai_acted: [],
      since_ai: 2,
      stale_ai: ["Vex", "Lyra"]
    }

    assert ExplorationTurns.companion_due(ctx) == "Vex"
    assert ExplorationTurns.companion_due(%{ctx | since_ai: 1}) == nil
    assert ExplorationTurns.brief(%{ctx | since_ai: 1}) =~ "Vex, Lyra"
    # With the human down, the companions take turns, longest silent first.
    assert ExplorationTurns.companion_due(%{ctx | humans: [], since_ai: 0}) == "Vex"

    assert ExplorationTurns.companion_due(%{ctx | humans: [], ai: ["Vex"], stale_ai: ["Vex"]}) ==
             nil

    assert ExplorationTurns.companion_due(%{ctx | stale_ai: []}) == nil
    assert ExplorationTurns.companion_due(nil) == nil
  end
end
