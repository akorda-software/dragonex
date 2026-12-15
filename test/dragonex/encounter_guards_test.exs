defmodule Dragonex.EncounterGuardsTest do
  # r15: the light-encounter line was never read in time (0/6 used), and in
  # C a skeleton shot the last dying PC dead with the whole party down.
  use ExUnit.Case, async: true
  import Dragonex.Test.Harness
  alias Dragonex.{Archetypes, I18n, Monsters, Tools, World}
  alias ExAgent.Session
  alias ExAgent.Session.SharedState

  defp session_for(world) do
    session =
      start_session(
        world: world,
        policy: :round_robin,
        participants: [p("dm"), p("Thane"), p("Lyra")]
      )

    assert {:ok, "dm"} = Session.start(session)
    session
  end

  defp ctx(session, roller \\ fn _ -> 10 end),
    do: %{deps: %{state: SharedState.new(session, "dm"), roller: roller}}

  test "a light encounter is flagged on the initiative receipt" do
    I18n.with_locale(:es, fn ->
      world =
        World.new(
          characters: %{
            "Thane" => Archetypes.fighter(),
            "Lyra" => Archetypes.wizard(),
            "Goblin" => Monsters.goblin(name: "Goblin")
          }
        )

      assert {:ok, msg} = Tools.roll_initiative(ctx(session_for(world)), [])
      assert msg =~ "Encuentro ligero"
      assert msg =~ "entra en la iniciativa"
    end)
  end

  test "with every PC down the attack on a dying PC is questioned" do
    I18n.with_locale(:es, fn ->
      down = fn c -> %{c | hp: 0} end

      world =
        World.new(
          phase: :combat,
          characters: %{
            "Thane" => down.(Archetypes.fighter()),
            "Lyra" => down.(Archetypes.wizard()),
            "Esqueleto" => Monsters.skeleton(name: "Esqueleto")
          }
        )

      assert {:error, msg} =
               Tools.make_attack(
                 ctx(session_for(world)),
                 "Esqueleto",
                 "Thane",
                 "shortbow",
                 "normal"
               )

      assert msg =~ "Todo el grupo está en el suelo"
    end)
  end
end
