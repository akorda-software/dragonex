defmodule Dragonex.CompanionCheckRetryTest do
  use ExUnit.Case, async: true

  import Dragonex.Test.Harness
  alias Dragonex.{Archetypes, PCAgent, RollLog, World}
  alias ExAgent.{Models.Test, Session}

  defp resolve(abilities) do
    vex = Archetypes.rogue()
    world = World.new(characters: %{"Vex" => vex})

    session =
      start_session(
        world: world,
        policy: {Dragonex.TurnPolicy.WorldDriven, dm: "dm"},
        participants: [p("Vex")]
      )

    {:ok, _} = Session.start(session)
    {:ok, recorder} = RollLog.start()
    roller = fn 20 -> 10 end
    log = %RollLog{recorder: recorder, base: roller}
    deps = Map.put(deps_for(session, "Vex", roller), :roll_log, log)

    checks =
      for ability <- abilities do
        tool_calls([call("ability_check", %{"who" => "Vex", "ability" => ability, "dc" => 12})])
      end

    model = %Test{script: checks ++ [narration("Escucho junto a la puerta.")]}
    agent = PCAgent.new(model, vex)
    assert {:ok, %{status: :succeeded}} = ExAgent.run(agent, "¿Oyes algo?", deps: deps)
    {RollLog.rejections(recorder), RollLog.entries(recorder)}
  end

  test "a Spanish ability gets the proficiency hint immediately, with one roll for the skill" do
    assert {[{"ability_check", hint}], [%{total: 15, against: ["dc", 15], dice: [[20, 10]]}]} =
             resolve(~w(sab perception))

    assert hint =~ "perception"
  end

  test "a malformed input followed by the proficiency hint leaves a retry to use the skill" do
    assert {[_, {"ability_check", hint}], [%{total: 15, outcome: :success}]} =
             resolve(~w(typo wis perception))

    assert hint =~ "perception"
  end

  test "confirming the same raw ability in another language rolls once without expertise" do
    assert {[_], [%{total: 11, outcome: :failure}]} = resolve(~w(sab wis))
  end
end
