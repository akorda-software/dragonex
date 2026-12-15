defmodule Dragonex.ExplorationStallWindowTest do
  # r6 audit: the stall detector never fired while a human played (every
  # declaration counted as progress) and read the oldest 8 events of its window.
  use ExUnit.Case, async: true

  alias Dragonex.{Archetypes, World}
  alias Dragonex.Game.{Guardrails, Instructions}

  defp dm(seq),
    do: %{type: :narration, actor: "dm", seq: seq, payload: %{"text" => "El mayordomo asiente."}}

  defp ask(seq),
    do: %{type: :action, actor: "Lyra", seq: seq, payload: %{"text" => "¿Y la runa?"}}

  defp turn(seq), do: %{type: :turn, actor: "dm", seq: seq, payload: %{"kind" => "start"}}

  defp pass(seq),
    do: %{
      type: :system,
      actor: "turnmaster",
      seq: seq,
      payload: %{"note" => "El turno pasa a Lyra."}
    }

  defp dice(seq), do: %{type: :dice, actor: "Lyra", seq: seq, payload: %{}}

  defp world, do: World.new(characters: %{"Lyra" => Archetypes.wizard()}, phase: :exploration)

  # Question, turn markers and the DM's answer, again and again.
  defp chatter(from, n),
    do:
      Enum.flat_map(0..(n - 1), fn i ->
        [ask(from + 4 * i), turn(from + 4 * i + 1), pass(from + 4 * i + 2), dm(from + 4 * i + 3)]
      end)

  test "human questions without any roll or state change are a stall" do
    assert Guardrails.exploration_limbo?(chatter(1, 4), world())
  end

  test "the newest events decide: an old roll does not hide a later stall, a new one ends it" do
    assert Guardrails.exploration_limbo?([dice(0) | chatter(1, 6)], world())
    refute Guardrails.exploration_limbo?(chatter(1, 6) ++ [dice(100)], world())
  end

  test "a couple of exchanges after setup are not a stall yet" do
    refute Guardrails.exploration_limbo?(chatter(1, 2), world())
  end

  test "a worn party is not offered new hostiles in the stall or post-combat blocks" do
    thane = %{Archetypes.fighter() | hp: 2}
    worn = World.new(characters: %{"Thane" => thane}, phase: :exploration)

    refute Instructions.dm_advance_instruction(worn) =~ "spawn_monster("
    refute Instructions.dm_post_combat_instruction(worn) =~ "spawn_monster"
    assert Instructions.dm_advance_instruction(world()) =~ "5. spawn_monster("
    assert Instructions.dm_post_combat_instruction(world()) =~ "4. Solo si la historia"
  end

  test "r9: a pending question makes the advance an answer, never a spawn" do
    assert Guardrails.awaiting_answer?([dm(1), ask(2), dm(3)], %{})

    refute Guardrails.awaiting_answer?(
             [
               ask(1),
               %{type: :action, actor: "Vex", seq: 2, payload: %{"text" => "Abro la puerta."}}
             ],
             %{}
           )

    refute Guardrails.awaiting_answer?([dm(1)], %{})

    text = Instructions.dm_advance_instruction(world(), question: true)
    assert text =~ "la respuesta ES el avance"
    refute text =~ "spawn_monster("
    assert text =~ "objetivo de la biblia ya se cumplió"
    assert Instructions.dm_advance_instruction(world()) =~ "objetivo de la biblia ya se cumplió"
  end

  test "r9: a looping PC conversation gets its own push" do
    text =
      Instructions.dm_conversation_stall_instruction(%{
        "from" => "Vex",
        "question" => "¿Se parece la marca al collar?"
      })

    assert text =~ "ya da vueltas"
    assert text =~ "ability_check"
  end
end
