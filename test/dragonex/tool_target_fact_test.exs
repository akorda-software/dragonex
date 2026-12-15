defmodule Dragonex.ToolTargetFactTest do
  @moduledoc """
  r15 E #61-#63: a target copied from the brief with its «(race …)» suffix
  was «not found». r15 D-4: a fact that also closed an errand was dropped
  whole; the world state in it is kept.
  """
  use ExUnit.Case, async: true

  alias Dragonex.{I18n, Monsters, Tools, World}

  test "the brief's suffix and case do not hide a registered target" do
    {:ok, w} = World.add_character(Monsters.goblin(name: "Far lane target, right")).(World.new())

    assert Tools.canonical_target(
             w,
             "Far lane target, right (race construct, class monster, level 1, enemy)"
           ) == "Far lane target, right"

    assert Tools.canonical_target(w, "far lane target, right") == "Far lane target, right"
    assert Tools.canonical_target(w, "the grate") == "the grate"
  end

  test "a fact keeps its world state when one clause is bookkeeping" do
    I18n.with_locale(:en, fn ->
      fact =
        Tools.scrub_fact(
          "Mira has the recovered ledger on the sheltered bank by the brook; the errand is complete."
        )

      assert fact =~ "Mira has the recovered ledger"
      refute fact =~ "errand"

      assert Tools.scrub_fact("The errand for Mira's ledger is complete.") == ""
    end)
  end
end
