defmodule Dragonex.TravelIntentTest do
  use ExUnit.Case, async: true

  alias Dragonex.{I18n, World}
  alias Dragonex.Game.Instructions

  defp travel(locale, declarations) do
    events =
      declarations
      |> Enum.with_index()
      |> Enum.map(fn {input, seq} ->
        {phase, text} = if is_tuple(input), do: input, else: {:exploration, input}
        %{seq: seq, actor: "Thane", type: :action, payload: %{"phase" => phase, "text" => text}}
      end)

    I18n.with_locale(locale, fn -> Instructions.travel_note(events, World.new()) end)
  end

  test "a conditional next step is not an immediate trip, even after a journey (r17 D)" do
    assert travel(:en, [
             "I follow the trail to the mill.",
             ~s(Thane steps back out of the mill. "Vex, show me that scrap of paper. Once we've read it, we follow that hurried trail toward the ford mill road, carefully.")
           ]) == ""

    assert travel(:es, ["Subimos por las escaleras.", "Cuando lo leamos, vamos al pueblo."]) == ""
    assert travel(:en, ["When we are ready, we'll go back to the village."]) == ""
    assert travel(:es, ["Si Lyra lo confirma, sigo el rastro hacia el norte."]) == ""
  end

  test "neither an order nor combat movement primes or completes a two-step trip" do
    assert travel(:es, ["Vex, sigue el rastro.", "Sigo las huellas."]) == ""
    assert travel(:en, ["I follow the tracks.", "Lyra, follow the trail."]) == ""
    assert travel(:en, ["I tell Vex to follow the trail.", "We follow the trail."]) == ""
    assert travel(:es, ["Sigo el rastro.", "Vex sigue las huellas."]) == ""
    assert travel(:es, ["¿Sigo el rastro?", "Sigo las huellas."]) == ""
    assert travel(:es, [{:combat, "Subo dos peldaños."}, "Subo al rellano."]) == ""
    assert travel(:en, [{"combat", "I head to the mill."}]) == ""
    assert travel(:en, ["I go to the edge. Captain, head to the village."]) == ""
  end

  test "a definite destination in a contraction or the actor's own voice is immediate" do
    for declaration <- [
          "I'll head to the mill.",
          "We’ll walk to the village.",
          "Thane heads to the tower."
        ] do
      assert travel(:en, [declaration]) =~ "TRAVEL PENDING"
    end

    assert travel(:es, ["Thane va al molino."]) =~ "VIAJE PENDIENTE"
    assert travel(:es, ["Quiero ir al pueblo."]) =~ "VIAJE PENDIENTE"
    assert travel(:es, ["Sigo el rastro, si no hay guardias.", "Sigo el sendero."]) == ""
    assert travel(:en, ["We head toward the village before dark."]) =~ "advance_time"
  end
end
