defmodule Dragonex.DeathAnnouncementTest do
  @moduledoc "r11 F: la muerte de un PJ se anuncia a la mesa una sola vez."
  use ExUnit.Case, async: false

  import Dragonex.Test.Harness

  alias Dragonex.{Archetypes, Games, World}
  alias Dragonex.Game.Combat

  setup do
    Dragonex.Test.Sandbox.start_shared!()
    :ok
  end

  test "a dead PC gets one ☠ note; a dying one gets none" do
    {:ok, game} =
      Games.create_game(
        title: "Muerte anunciada",
        roster: [{Archetypes.fighter(), :human}, {Archetypes.wizard(), :ai}]
      )

    world =
      [Archetypes.fighter(), Archetypes.wizard()]
      |> Enum.reduce(World.new(), fn c, w ->
        {:ok, w} = World.add_character(c).(w)
        w
      end)
      |> put_in([Access.key(:characters), "Thane", Access.key(:hp)], 0)
      |> put_in([Access.key(:characters), "Thane", Access.key(:death_saves)], %{
        successes: 0,
        fails: 3
      })
      |> put_in([Access.key(:characters), "Lyra", Access.key(:hp)], 0)

    session = start_session(world: world, policy: :round_robin, participants: [p("dm")])
    state = %Dragonex.Game{game_id: game.id, session: session}

    Combat.announce_deaths(state)
    Combat.announce_deaths(state)

    notes =
      for e <- Games.list_events(game.id), e.payload["kind"] == "pc_death", do: e.payload["note"]

    assert notes == ["☠ Thane ha muerto."]
  end

  test "pauses once when the last living human PC dies while an AI companion survives" do
    {:ok, game} =
      Games.create_game(
        title: "Humano caído pausa IA",
        roster: [{Archetypes.fighter(), :human}, {Archetypes.rogue(), :ai}]
      )

    world =
      [Archetypes.fighter(), Archetypes.rogue()]
      |> Enum.reduce(World.new(), fn c, w ->
        {:ok, w} = World.add_character(c).(w)
        w
      end)
      |> put_in([Access.key(:characters), "Thane", Access.key(:hp)], 0)
      |> put_in([Access.key(:characters), "Thane", Access.key(:death_saves)], %{
        successes: 0,
        fails: 3
      })

    session = start_session(world: world, policy: :round_robin, participants: [p("dm")])

    state = %Dragonex.Game{
      game_id: game.id,
      session: session,
      status: :running,
      participants: %{
        "dm" => %{kind: :other},
        "Thane" => %{kind: :human},
        "Vex" => %{kind: :ai}
      }
    }

    {state, fresh} = Combat.announce_deaths_with_names(state)
    assert fresh == ["Thane"]

    paused = Combat.maybe_pause_all_humans_dead(state, fresh)
    assert paused.status == :paused

    pause_notes =
      for e <- Games.list_events(game.id),
          e.payload["kind"] == "humans_dead_pause",
          do: e.payload["note"]

    assert length(pause_notes) == 1

    # Resuming afterwards does not immediately re-pause because no fresh death occurred.
    resumed = %{paused | status: :running}
    {resumed, second_fresh} = Combat.announce_deaths_with_names(resumed)
    assert second_fresh == []
    assert Combat.maybe_pause_all_humans_dead(resumed, second_fresh).status == :running
  end

  test "does not auto-pause on TPK (party_dead lets the DM narrate the epilogue)" do
    {:ok, game} =
      Games.create_game(
        title: "TPK epílogo",
        roster: [{Archetypes.fighter(), :human}, {Archetypes.rogue(), :ai}]
      )

    world =
      [Archetypes.fighter(), Archetypes.rogue()]
      |> Enum.reduce(World.new(), fn c, w ->
        {:ok, w} = World.add_character(c).(w)
        w
      end)
      |> put_in([Access.key(:characters), "Thane", Access.key(:hp)], 0)
      |> put_in([Access.key(:characters), "Thane", Access.key(:death_saves)], %{
        successes: 0,
        fails: 3
      })
      |> put_in([Access.key(:characters), "Vex", Access.key(:hp)], 0)
      |> put_in([Access.key(:characters), "Vex", Access.key(:death_saves)], %{
        successes: 0,
        fails: 3
      })

    session = start_session(world: world, policy: :round_robin, participants: [p("dm")])

    state = %Dragonex.Game{
      game_id: game.id,
      session: session,
      status: :running,
      participants: %{
        "dm" => %{kind: :other},
        "Thane" => %{kind: :human},
        "Vex" => %{kind: :ai}
      }
    }

    {state, fresh} = Combat.announce_deaths_with_names(state)
    assert Combat.maybe_pause_all_humans_dead(state, fresh).status == :running
  end
end
