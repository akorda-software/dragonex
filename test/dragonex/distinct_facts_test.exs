defmodule Dragonex.DistinctFactsTest do
  use ExUnit.Case, async: true

  test "a restated fact is not new progress for the stall detector (r13 B)" do
    facts = [
      "Mira handed the ledger to Thane.",
      "A second orc column with spears and torches is crossing the hills behind the first wave toward the western ditch.",
      "Vex scouted the rampart and saw the second orc column, with torches and spears, crossing the ridge toward the western ditch behind the first wave."
    ]

    assert Dragonex.Game.distinct_facts(facts) == Enum.take(facts, 2)
  end

  test "different facts are all kept" do
    facts = ["The gate is barred.", "Joren limps to the infirmary.", "The orcs light the ram."]
    assert Dragonex.Game.distinct_facts(facts) == facts
  end
end
