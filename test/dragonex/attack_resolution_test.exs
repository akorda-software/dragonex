defmodule Dragonex.AttackResolutionTest do
  # r12 F #102, #218: a declared attack on a present hostile, in combat and on
  # the human's own turn, was closed without any tool. Bounced once per beat.
  use ExUnit.Case, async: true
  import Dragonex.Test.Harness

  alias Dragonex.{Archetypes, Monsters, RollLog, World}
  alias Dragonex.Game.AttackResolution
  alias ExAgent.Session.SharedState

  defp deps(text, opts \\ []) do
    world =
      [Archetypes.rogue(), Monsters.orc(name: "Orco marcado")]
      |> Enum.reduce(World.new(phase: Keyword.get(opts, :phase, :combat)), fn c, w ->
        {:ok, w} = World.add_character(c).(w)
        w
      end)

    {:ok, world} = World.set_current_combatant(Keyword.get(opts, :turn, "Vex")).(world)
    session = start_session(world: world, policy: :round_robin, participants: [p("Vex"), p("dm")])
    {:ok, recorder} = RollLog.start()

    %{
      state: SharedState.new(session, "Vex"),
      beat: %{actor: "Vex", human_declaration: text},
      roll_log: %RollLog{recorder: recorder}
    }
  end

  @attack "Rodeo al orco y le clavo la daga en el costado."

  test "an unrolled attack on a named hostile is owed once" do
    deps = deps(@attack)
    assert AttackResolution.unresolved?(deps)
    refute AttackResolution.unresolved?(deps)
  end

  test "dice already rolled, no hostile named, a question, off-turn or exploration: nothing owed" do
    refute AttackResolution.unresolved?(deps("Me agacho detrás del tronco y espero."))
    refute AttackResolution.unresolved?(deps("¿Puedo atacar al orco desde aquí?"))
    refute AttackResolution.unresolved?(deps(@attack, turn: "Orco marcado"))
    refute AttackResolution.unresolved?(deps(@attack, phase: :exploration))

    rolled = deps(@attack)
    RollLog.note_replay(rolled.roll_log, "make_attack")
    refute AttackResolution.unresolved?(rolled)
  end

  test "moving to cut off a retreat is not an attack; a clitic shot is (r14 F #63, C #248)" do
    refute AttackResolution.unresolved?(
             deps("Voy a rodear al orco por la izquierda para cortarle la retirada.")
           )

    assert AttackResolution.unresolved?(
             deps("Tengo el rayo de escarcha listo para lanzarlo: ¡dispárale ahora al orco!")
           )

    assert Dragonex.Events.declares_attack_or_spell?("¡Dispárale al orco!")
  end

  test "an order to someone else in quotes is not the actor's attack (r16 B #82)" do
    refute AttackResolution.unresolved?(
             deps(
               "Vex ducks behind the merlon and calls down to the nearest archer. " <>
                 ~s("Orc on the wall's edge! Shoot where the arrow came from, and I'll go hunt it myself.") <>
                 " He edges along the parapet toward the spot."
             )
           )

    refute AttackResolution.unresolved?(deps("I tell the archers to shoot the orc."))
    assert AttackResolution.unresolved?(deps("I stab the orc in the ribs."))
  end
end
