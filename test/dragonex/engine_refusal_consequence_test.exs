defmodule Dragonex.EngineRefusalConsequenceTest do
  # r15 E: five Magic Missiles refused for want of slots; the resolver's
  # account was scrubbed or skipped the name and the player saw nothing.
  use ExUnit.Case, async: true
  alias Dragonex.{Events, I18n, RollLog}

  defp deps do
    {:ok, recorder} = RollLog.start()
    log = %RollLog{recorder: recorder}
    %{beat: %{actor: "Lyra", pc_names: ["Lyra", "Thane"], character_names: []}, roll_log: log}
  end

  @payload %{kind: :human_declaration, text: "I cast Magic Missile at the far target."}

  test "an unexplained refusal publishes the engine's reason" do
    deps = deps()

    RollLog.note_rejection(
      deps.roll_log,
      "cast_spell",
      "Lyra has no level 1 spell slots left (they must rest to recover them). Cantrips are always available."
    )

    I18n.with_locale(:en, fn ->
      assert [{"dm", %{kind: :consequence, text: text, rejected: true}}] =
               Events.consequence(deps, "The steward watches the lane.", @payload, true)

      assert text == "Lyra has no level 1 spell slots left."
    end)
  end

  test "a missing target is left to the DM" do
    deps = deps()

    I18n.with_locale(:en, fn ->
      RollLog.note_rejection(deps.roll_log, "cast_spell", "the target does not exist: Far target")

      assert Events.consequence(deps, "The steward watches the lane.", @payload, true) == []
    end)
  end
end
