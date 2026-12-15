defmodule Dragonex.UnresolvedIntentInstructionTest do
  use ExUnit.Case, async: true

  alias Dragonex.Game.Instructions
  alias Dragonex.Games.GameEvent

  defp turn(seq, actor, id),
    do: %GameEvent{
      seq: seq,
      type: :turn,
      actor: actor,
      payload: %{"kind" => "start", "turn_id" => id}
    }

  defp voice(seq, actor, id, text),
    do: %GameEvent{
      seq: seq,
      type: :narration,
      actor: actor,
      payload: %{
        "text" => text,
        "turn_id" => id,
        "kind" => "human_declaration",
        "complete" => true
      }
    }

  defp dice(seq, id),
    do: %GameEvent{seq: seq, type: :dice, actor: "Thane", payload: %{"turn_id" => id}}

  defp note(seq),
    do: %GameEvent{
      seq: seq,
      type: :system,
      actor: "turnmaster",
      payload: %{"note" => "El turno pasa al DM."}
    }

  @attack "Entro y ataco a la rata más cercana."

  # 1005/31–38: the DM narrated Thane's miss although no attack was rolled.
  test "a human declaration that applied no rules is flagged as pending for the DM" do
    events = [
      turn(26, "Thane", "t"),
      voice(31, "Thane", "t", @attack),
      note(32),
      turn(33, "dm", "d")
    ]

    hint = Instructions.unresolved_human_intent(events)
    assert hint =~ "La declaración de Thane no aplicó reglas ni tiradas"
    assert hint =~ "no narres su resultado como ocurrido"
    assert hint =~ @attack
  end

  test "a rolled declaration, an older human turn or another actor in between give no hint" do
    rolled = [
      turn(1, "Thane", "t"),
      dice(2, "t"),
      voice(3, "Thane", "t", @attack),
      turn(4, "dm", "d")
    ]

    assert Instructions.unresolved_human_intent(rolled) == ""

    bot_between = [
      turn(1, "Thane", "t"),
      voice(2, "Thane", "t", @attack),
      turn(3, "Lyra", "l"),
      turn(4, "dm", "d")
    ]

    assert Instructions.unresolved_human_intent(bot_between) == ""
    assert Instructions.unresolved_human_intent([turn(1, "dm", "d")]) == ""
  end

  # r4 audit (tower): the engine refused Detect Magic, the consequence said
  # so, and the DM repeated the refusal three times because of the pending
  # note. r10: the DM re-narrated ~15 of 32 consequences, so the note now says
  # the action is resolved and quotes it.
  test "a declaration whose consequence was already published is marked resolved" do
    consequence = %GameEvent{
      seq: 3,
      type: :narration,
      actor: "dm",
      payload: %{
        "text" => "Thane no conoce ese conjuro: solo lleva su espada larga.",
        "turn_id" => "t",
        "kind" => "consequence"
      }
    }

    events = [
      turn(1, "Thane", "t"),
      voice(2, "Thane", "t", "Lanzo detectar magia."),
      consequence,
      turn(4, "dm", "d")
    ]

    hint = Instructions.unresolved_human_intent(events)
    assert hint =~ "YA RESUELTA"
    assert hint =~ "Thane no conoce ese conjuro"
    assert hint =~ "No la repitas"
    refute hint =~ "INTENCIÓN PENDIENTE"
  end

  test "a resolved declaration that asked a question keeps it open (r14 E-3)" do
    consequence = %GameEvent{
      seq: 3,
      type: :narration,
      actor: "dm",
      payload: %{
        "text" => "Thane deja el anillo sobre la mesa del tabernero.",
        "turn_id" => "t",
        "kind" => "consequence"
      }
    }

    events = [
      turn(1, "Thane", "t"),
      voice(2, "Thane", "t", "Dejo el anillo en la mesa. «¿Quién te lo vendió?»"),
      consequence,
      turn(4, "dm", "d")
    ]

    hint = Instructions.unresolved_human_intent(events)
    assert hint =~ "YA RESUELTA"
    assert hint =~ "¿Quién te lo vendió?"
    assert hint =~ "que responda ahora"
  end

  # r10 E #138/#253/#267: «we rest» was narrated and nobody rested.
  test "a declared rest asks the DM for rest_party until a rest is rolled" do
    events = [
      turn(1, "Lyra", "t"),
      voice(2, "Lyra", "t", "Then we'll rest in the alcove for an hour."),
      turn(3, "dm", "d")
    ]

    hint = Instructions.unresolved_human_intent(events)
    assert hint =~ "DESCANSO DECLARADO"
    assert hint =~ "rest_party"

    rested =
      events ++
        [
          %GameEvent{
            seq: 4,
            type: :dice,
            actor: "dm",
            payload: %{"kind" => "heal", "reason" => "short rest (1d8)", "turn_id" => "d"}
          }
        ]

    refute Instructions.unresolved_human_intent(rested) =~ "DESCANSO DECLARADO"

    assert Instructions.unresolved_human_intent([
             turn(1, "Lyra", "t"),
             voice(2, "Lyra", "t", "Examino el altar."),
             turn(3, "dm", "d")
           ]) =~ "no aplicó reglas"
  end

  test "a resolved human turn stays resolved across a companion's watch (r12 D #65)" do
    consequence = %GameEvent{
      seq: 3,
      type: :narration,
      actor: "dm",
      payload: %{
        "text" => "Thane rebusca entre los sacos y no encuentra nada.",
        "turn_id" => "t",
        "kind" => "consequence"
      }
    }

    events = [
      turn(1, "Thane", "t"),
      voice(2, "Thane", "t", "Rebusco entre los sacos."),
      consequence,
      turn(4, "dm", "d1"),
      turn(5, "Lyra", "l"),
      turn(6, "dm", "d2")
    ]

    hint = Instructions.unresolved_human_intent(events)
    assert hint =~ "YA RESUELTA"
    assert hint =~ "no encuentra nada"

    long_ago =
      events ++ for(i <- 7..16, do: turn(i, if(rem(i, 2) == 0, do: "dm", else: "Lyra"), "x#{i}"))

    assert Instructions.unresolved_human_intent(long_ago) == ""
  end

  test "orders, later plans and a swung gate are not the actor's own attack (r15 B, E)" do
    for text <- [
          "Sergeant, tell the archers to shoot the torch-bearers the moment the gate opens.",
          "Steward, before I cast again, I'd like to ask how the circle works.",
          "Hold the bar a moment before you swing it wide."
        ] do
      events = [
        turn(1, "Vex", "t"),
        voice(2, "Vex", "t", text),
        %GameEvent{
          seq: 3,
          type: :narration,
          actor: "dm",
          payload: %{
            "text" => "Vex waits by the gate.",
            "turn_id" => "t",
            "kind" => "consequence",
            "rejected" => false
          }
        },
        turn(4, "dm", "d")
      ]

      hint =
        Dragonex.I18n.with_locale(:en, fn -> Instructions.unresolved_human_intent(events) end)

      refute hint =~ "PENDING TARGET", text
      refute hint =~ "OBJETIVO PENDIENTE", text
    end
  end

  test "an attack closed without dice or refusal is owed a target, not marked resolved (r14 E #10)" do
    closure = fn rejected ->
      %GameEvent{
        seq: 3,
        type: :narration,
        actor: "dm",
        payload: %{
          "text" => "Lyra apunta al muñeco de paja, que aún no está registrado.",
          "turn_id" => "t",
          "kind" => "consequence",
          "rejected" => rejected
        }
      }
    end

    events = fn rejected ->
      [
        turn(1, "Lyra", "t"),
        voice(2, "Lyra", "t", "Lanzo proyectil mágico contra el muñeco de paja más cercano."),
        closure.(rejected),
        turn(4, "dm", "d")
      ]
    end

    hint = Instructions.unresolved_human_intent(events.(false))
    assert hint =~ "OBJETIVO PENDIENTE"
    assert hint =~ "spawn_monster"

    assert Instructions.unresolved_human_intent(events.(true)) =~ "YA RESUELTA"
  end
end
