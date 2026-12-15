defmodule Dragonex.Game.DyingOutOfCombat do
  @moduledoc """
  Out of combat a dying PC still makes a death save every turn (RAW), but
  without initiative nobody gave them one: r8 closed a fight with Lyra dying
  and four Medicine attempts followed with no save, so she could not die.

  At the start of each fresh DM turn in exploration the engine rolls one death
  save for every present PC who is dying (0 HP, neither stable nor dead) and
  publishes the dice like any other engine roll. The DM then narrates it.
  """
  alias Dragonex.{Actions, Character, RollLog, World}
  alias Dragonex.Game.Persistence
  alias ExAgent.Session

  @doc "Present PCs at 0 HP that are neither stable nor dead, by name."
  @spec dying(World.t()) :: [String.t()]
  def dying(%World{phase: :exploration} = world) do
    world
    |> World.present_characters()
    |> Enum.filter(fn {name, c} -> dying?(world, name, c) end)
    |> Enum.map(&elem(&1, 0))
    |> Enum.sort()
  end

  def dying(_world), do: []

  defp dying?(world, name, %Character{side: "pc", hp: hp, max_hp: max} = c)
       when is_integer(hp) and hp <= 0 and is_integer(max) and max > 0,
       do: not World.stable?(c) and not World.dead?(world, name)

  defp dying?(_, _, _), do: false

  @doc """
  Roll and commit the saves. Returns `{world, messages}`; on any failure the
  world is left untouched and no message is returned.
  """
  @spec roll(map(), World.t(), String.t()) :: {World.t(), [String.t()]}
  def roll(state, %World{} = world, proposer) do
    case dying(world) do
      [] -> {world, []}
      names -> commit(state, world, proposer, names)
    end
  end

  defp commit(state, world, proposer, names) do
    roller = state.roller || (&Dragonex.Dice.roll/1)
    {:ok, recorder} = RollLog.start()
    roll_log = %RollLog{base: roller, recorder: recorder}

    try do
      with {:ok, candidate, messages} <- apply_saves(world, names, roller, roll_log),
           notes = Enum.map(messages, &%{note: &1}),
           {:ok, entries} <-
             Persistence.persist_roll_change(
               state,
               candidate,
               RollLog.entries(recorder),
               proposer,
               %{round: world.round, phase: world.phase, timing: "death_save"},
               notes
             ),
           {:ok, _} <- Session.update_state(state.session, proposer, fn _ -> {:ok, candidate} end) do
        Persistence.publish_rolls(state, entries)
        {candidate, messages}
      else
        _ -> {world, []}
      end
    after
      RollLog.stop(recorder)
    end
  end

  defp apply_saves(world, names, roller, roll_log) do
    Enum.reduce_while(names, {:ok, world, []}, fn name, {:ok, acc, messages} ->
      with {:ok, message, change} <- Actions.death_save(acc, name, roller, roll_log),
           {:ok, next} <- change.(acc) do
        {:cont, {:ok, next, messages ++ [message]}}
      else
        error -> {:halt, error}
      end
    end)
  end
end
