defmodule Dragonex.R16FlowTest do
  # r16 audit: flows that left the table waiting (A-1, E-1).
  use ExUnit.Case, async: true

  alias Dragonex.Game.{Combat, Instructions}
  alias Dragonex.I18n

  defp declaration(seq, actor, text),
    do: %{
      seq: seq,
      type: :narration,
      actor: actor,
      payload: %{"kind" => "human_declaration", "text" => text}
    }

  @thane ~s(Thane se queda junto a la mesa. "Lyra, ¿puedes decirme qué pieza falta para cerrar la runa? ) <>
           ~s(Yo voy a buscar en la mesa algo que sirva de contrapeso para retirar las notas de la escarcha.")

  test "a question plus an own action leaves the action pending for the DM (r16 A #259)" do
    events = [
      declaration(1, "Thane", @thane),
      %{seq: 2, type: :narration, actor: "Lyra", payload: %{}}
    ]

    note =
      I18n.with_locale(:es, fn ->
        Instructions.conversation_own_action_note(events, %{"from" => "Thane"})
      end)

    assert note =~ "ACCIÓN PROPIA PENDIENTE"
    assert note =~ "Yo voy a buscar en la mesa algo que sirva de contrapeso"
    refute note =~ "¿puedes"

    narrated = events ++ [%{seq: 3, type: :narration, actor: "dm", payload: %{}}]
    assert Instructions.conversation_own_action_note(narrated, %{"from" => "Thane"}) == ""

    rolled = events ++ [%{seq: 3, type: :dice, actor: "Thane", payload: %{}}]
    assert Instructions.conversation_own_action_note(rolled, %{"from" => "Thane"}) == ""
  end

  test "only a question, an order or a trip owes nothing" do
    for text <- [
          "Lyra, ¿qué pieza falta?",
          "Vex, cubre la escalera. Lyra, ¿qué ves?",
          "Vamos hacia el molino. ¿Alguien sabe el camino?",
          "Mira, what did the stranger look like?"
        ] do
      assert Instructions.conversation_own_action_note([declaration(1, "Thane", text)], %{
               "from" => "Thane"
             }) == "",
             text
    end

    assert Instructions.conversation_own_action_note(
             [
               declaration(
                 1,
                 "Vex",
                 "Mira, did anyone ask about the book? I'll check the shelf behind her."
               )
             ],
             %{"from" => "Vex"}
           ) =~ "I'll check the shelf"
  end

  test "a creature spawned after a successful calming check does not force initiative (r16 E #26)" do
    calm = %{kind: :check, outcome: :success, reason: "Animal Handling (WIS) check"}
    assert Combat.calmed?([calm])
    assert Combat.calmed?([%{calm | reason: "chequeo de Trato con Animales (SAB)"}])
    refute Combat.calmed?([%{calm | outcome: :failure}])
    refute Combat.calmed?([%{calm | reason: "Perception (WIS) check"}])
    refute Combat.calmed?([])
  end
end

defmodule Dragonex.R16UnpublishedTextTest do
  # r16 E #12: the steward's answer went out as free text, exAgent asked for
  # final_result and the model closed with «The steward's answer hangs in the air».
  use ExUnit.Case, async: true

  alias Dragonex.Narration.Contract
  alias Dragonex.RollLog
  alias ExAgent.Message.{Part, Request, Response}

  @answer "The steward folds his hands: the second trial is the bridge of ropes, and only one of you may cross it at a time while the others hold the anchor."

  defp messages(free) do
    [
      %Request{parts: [%Part.User{content: "Answer the steward question."}]},
      %Response{parts: [%Part.Text{content: free}]},
      %Request{parts: [%Part.Retry{content: "Please call final_result to return your answer."}]},
      %Response{parts: [%Part.ToolCall{tool_name: "final_result", tool_call_id: "1", args: %{}}]}
    ]
  end

  setup do
    {:ok, recorder} = RollLog.start()
    on_exit(fn -> if Process.alive?(recorder), do: RollLog.stop(recorder) end)
    %{deps: %{roll_log: %RollLog{recorder: recorder}}}
  end

  test "a summary that drops the unpublished free text is sent back once", %{deps: deps} do
    summary = "The steward's answer hangs in the air."

    assert {:error, {:unpublished_text, @answer}} =
             Contract.unpublished_text(messages(@answer), summary, deps)

    assert :ok = Contract.unpublished_text(messages(@answer), summary, deps)
    assert Contract.feedback({:unpublished_text, @answer}) =~ "bridge of ropes"
  end

  test "a closure that keeps the text, short text, or text from an older beat passes", %{
    deps: deps
  } do
    assert :ok = Contract.unpublished_text(messages(@answer), @answer, deps)
    assert :ok = Contract.unpublished_text(messages("Fine."), "Something else entirely.", deps)

    older = [
      %Response{parts: [%Part.Text{content: @answer}]},
      %Request{parts: [%Part.User{content: "Next beat."}]},
      %Response{parts: [%Part.ToolCall{tool_name: "final_result", tool_call_id: "2", args: %{}}]}
    ]

    assert :ok = Contract.unpublished_text(older, "A new line.", deps)
  end
end
