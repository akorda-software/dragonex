defmodule Dragonex.ReplayedRollConsequenceTest do
  # r11 B-4: a retried beat replayed Vex's committed death save; the new
  # attempt's roll log was empty, so his closing account was never published.
  use ExUnit.Case, async: true
  alias Dragonex.{Events, RollLog}

  defp deps do
    {:ok, recorder} = RollLog.start()
    log = %RollLog{recorder: recorder}
    %{beat: %{actor: "Vex", pc_names: ["Vex", "Thane"], character_names: []}, roll_log: log}
  end

  @payload %{kind: :human_declaration, text: "I try to crawl toward the ledge."}
  @raw "Vex's death save comes up a failure; the crawl toward the ledge cannot begin."

  test "without dice or a replay the closing text is not published" do
    assert Events.consequence(deps(), @raw, @payload, true) == []
  end

  test "a replayed death save counts as rolled" do
    deps = deps()
    RollLog.note_replay(deps.roll_log, "make_death_save")

    assert [{"dm", %{kind: :consequence, text: text}}] =
             Events.consequence(deps, @raw, @payload, true)

    assert text =~ "death save"
  end

  test "a replayed scene change does not" do
    deps = deps()
    RollLog.note_replay(deps.roll_log, "set_scene")
    assert Events.consequence(deps, @raw, @payload, true) == []
  end
end
