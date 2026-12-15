defmodule Dragonex.GameResourceRestartTest do
  use ExUnit.Case, async: false
  @moduletag :capture_log

  import Dragonex.Test.Harness
  alias Dragonex.{Character, Codec, Game, Games, Item, World}
  alias Dragonex.Heroes.Equipment
  alias ExAgent.Models.Test

  setup do
    Dragonex.Test.Sandbox.start_shared!()
    :ok
  end

  # Each case goes through the real PC tool, with the next model response
  # suspended until after we inspect the immediate PubSub and SQL result.
  for {class, name, args, initial, expected} <- [
        {"fighter", "second_wind", %{}, [], [second_wind_used: true, hp: 6]},
        {"fighter", "action_surge", %{"target" => "Ogro", "weapon" => "shortbow"},
         [
           weapons: [Equipment.weapon("shortbow")],
           inventory: [%Item{kind: :gear, name: "arrows", qty: 1}]
         ], [action_surge_used: true, inventory: []]},
        {"barbarian", "start_rage", %{}, [], [raging: true, rage_uses_used: 1]},
        {"paladin", "lay_on_hands", %{"target" => "Ada", "amount" => 3}, [lay_on_hands_pool: 10],
         [lay_on_hands_pool: 7, hp: 6]},
        {"paladin", "divine_sense", %{}, [divine_sense_uses: 1], [divine_sense_uses: 0]},
        {"monk", "flurry_of_blows", %{"target" => "Ogro"}, [ki: 2], [ki: 1]},
        {"bard", "bardic_inspiration", %{"target" => "Paz"}, [bardic_inspiration_uses: 1],
         [bardic_inspiration_uses: 0]},
        {"cleric", "turn_undead", %{}, [], [channel_divinity_used: true]},
        {"druid", "wild_shape", %{"beast" => "wolf"}, [wild_shape_uses: 2], [wild_shape_uses: 1]},
        {"wizard", "arcane_recovery", %{}, [], [arcane_recovery_used: true]},
        {"fighter", "short_rest", %{"target" => "Ada", "hit_dice" => 1}, [], [hp: 4]},
        {"rogue", "make_attack",
         %{
           "attacker" => "Ada",
           "target" => "Ogro",
           "weapon" => "dagger",
           "throw_distance_ft" => 15
         }, [inventory: [%Item{name: "dagger", kind: :weapon, qty: 1}]], [inventory: []]}
      ] do
    test "#{name} broadcasts its paid effect before narration and survives SQL restart" do
      hero =
        Character.new(
          [name: "Ada", class: unquote(class), level: 2, hp: 3, max_hp: 20] ++
            unquote(Macro.escape(initial))
        )

      tool = unquote(name)
      args = unquote(Macro.escape(args))

      args =
        if tool in ["short_rest", "make_attack"], do: args, else: Map.put(args, "who", hero.name)

      paid = play_and_restart(hero, tool, args)

      for {field, value} <- unquote(Macro.escape(expected)) do
        assert Map.fetch!(paid.characters["Ada"], field) == value
      end

      check_effect(tool, paid)
    end
  end

  defp check_effect("short_rest", w), do: assert(w.rest_state["Ada"]["hit_dice_used"] == 1)
  defp check_effect("arcane_recovery", w), do: assert(w.spell_slots["Ada"] == %{1 => 3})
  defp check_effect("wild_shape", w), do: assert(w.characters["Ada"].wild_shape.beast == "wolf")
  defp check_effect("bardic_inspiration", w), do: assert(w.characters["Paz"].inspired)
  defp check_effect(_, _), do: :ok

  defp play_and_restart(hero, tool, args) do
    ally = Character.new(name: "Paz", hp: 10, max_hp: 10)
    enemy = Character.new(name: "Ogro", side: "enemy", hp: 40, max_hp: 40)

    {:ok, game} =
      Games.create_game(title: "Recursos", roster: [{hero, :ai}, {ally, :human}, {enemy, :ai}])

    id = game.id
    w = Games.load_world(game)
    {:ok, w} = if tool == "arcane_recovery", do: World.consume_slot("Ada", 1).(w), else: {:ok, w}
    {:ok, _} = Games.save_state(id, w, "Ada", w.round, :paused)
    owner = self()

    prepare = fn _, _ ->
      send(owner, {:ready, self()})
      receive do: (:proceed -> tool_calls([call(tool, args)]))
    end

    block = fn _, _ ->
      send(owner, :completed)
      receive do: (:finish -> narration("Observo el camino."))
    end

    {:ok, pid} =
      Game.ensure_started(id, model: %Test{script: [prepare, block]}, roller: fn _ -> 1 end)

    try do
      assert :ok = Game.resume(pid)
      assert_receive {:ready, run}, 2_000
      Phoenix.PubSub.subscribe(Dragonex.PubSub, Game.Persistence.topic(id))
      send(run, :proceed)
      assert_receive {:game_updated, ^id}, 2_000
      assert_receive :completed, 2_000
      paid = Game.world(pid)
      assert [%{"name" => ^tool}] = paid.actor_checkpoint["tools"]
      assert Games.load_world(Games.get_game(id)) == paid

      assert paid |> Codec.encode() |> Jason.encode!() |> Jason.decode!() |> Codec.decode() ==
               paid

      assert :ok = Game.pause(pid)
      {:ok, reopened} = Game.restart(id, model: %Test{})
      assert reopened != pid
      assert Game.world(reopened) == paid
      paid
    after
      Game.Supervisor.stop_game(id)
    end
  end
end
