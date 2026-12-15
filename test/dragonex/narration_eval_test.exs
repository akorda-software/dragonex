defmodule Dragonex.NarrationEvalTest do
  use ExUnit.Case, async: true
  alias Dragonex.{Archetypes, DM, Events, PCAgent}
  alias ExAgent.{Eval, Models.Test}
  import Dragonex.Test.Harness, only: [narration: 1]

  test "published prose preserves an NPC recipient and leaves another player's gestures to them" do
    delivery = sample("pc_vex_npc_recipient")

    cases = [
      Eval.Case.new("dm_iria_clitic_gesture", sample("dm_iria_clitic_gesture"),
        run_opts: [actor: "dm"],
        expected:
          "Las tres respuestas se posan sobre la mesa como piedras en el agua, cada una con su propio centro: la luz como mapa, el bosque como memoria, la jarra como medida. El calor de la cocina sigue llegando por la puerta entreabierta mientras la tarde se alarga sobre el roble."
      ),
      Eval.Case.new("pc_vex_npc_recipient", delivery,
        run_opts: [actor: "Vex"],
        expected: delivery
      )
    ]

    target = fn raw, opts ->
      actor = opts[:actor]
      model = %Test{script: [narration(raw)]}

      agent =
        if actor == "dm",
          do: DM.new(model),
          else: PCAgent.new(model, Archetypes.rogue(name: actor))

      deps = %{
        beat: %{game_id: 1, turn_id: "offline", actor: actor, pc_names: ["Iria del Alba", "Vex"]}
      }

      with {:ok, result} <- ExAgent.run(agent, "Turno", deps: deps),
           {:ok, speech, _} <- Events.prepare_speech(deps, result.output.text, true) do
        {:ok, %{result | output: speech}}
      end
    end

    report = Eval.run(target, cases, evaluators: [Eval.equals()])
    assert report.summary.passed == 2, Eval.Report.format(report)
  end

  defp sample(name) do
    Path.join([__DIR__, "../fixtures/narration", name <> ".txt"]) |> File.read!() |> String.trim()
  end
end
