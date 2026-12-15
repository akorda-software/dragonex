defmodule Dragonex.GamePotionTest do
  use ExUnit.Case, async: false
  @moduletag :capture_log
  import Dragonex.Test.Harness
  alias Dragonex.{Actions, Character, Codec, Game, Games, Item, Repo, RollLog, World}
  alias Dragonex.Game.Persistence
  alias Dragonex.Heroes.Spells
  alias ExAgent.Models.Test

  setup do
    Dragonex.Test.Sandbox.start_shared!()
    :ok
  end

  # Pause the model between tool calls, so a later narration or handoff
  # cannot supply the notification we expect from the actual rule commit.
  defp gate(tag, result) do
    owner = self()

    fn _, _ ->
      send(owner, {tag, self()})
      receive do: (:proceed -> result)
    end
  end

  defp drink(item, opts \\ %{}) do
    tool_calls([call("use_potion", Map.merge(%{"who" => "Sira", "item" => item}, opts))])
  end

  defp movements(events), do: Enum.filter(events, &(&1.payload["kind"] == "inventory_movement"))
  defp dice(events), do: Enum.filter(events, &(&1.type == :dice))

  defp exploring(script) do
    potion = %Item{name: "poción mayor de curación", qty: 2, kind: :gear}
    hero = Character.new(name: "Sira", hp: 1, max_hp: 30, inventory: [potion])
    {:ok, game} = Games.create_game(title: "Exploración", roster: [{hero, :ai}])
    w = Games.load_world(game)
    {:ok, _} = Games.save_state(game.id, w, "Sira", w.round, :paused)
    {:ok, pid} = Game.ensure_started(game.id, model: %Test{script: script}, roller: fn 4 -> 2 end)
    {game.id, pid}
  end

  test "an exploration retry with another alias cannot drink the second potion" do
    {id, pid} =
      exploring([
        drink("greater healing potion"),
        ExAgent.Message.new_response([], finish_reason: :length),
        drink("mayor", %{"target" => "Sira"}),
        gate(:retried, narration("Sira recoge el frasco."))
      ])

    try do
      assert :ok = Game.resume(pid)
      assert_receive {:retried, _}, 2_000
      assert :ok = Game.pause(pid)
      w = Game.world(pid)
      assert w.characters["Sira"].hp == 13
      assert [%{qty: 1}] = w.characters["Sira"].inventory
      assert w.turn_state == %{}
      assert Games.load_world(Games.get_game(id)) == w
      events = Games.list_events(id)
      assert [%{payload: %{"total" => 12}}] = dice(events)
      assert [%{payload: %{"quantity" => 1}}] = movements(events)
    after
      Game.Supervisor.stop_game(id)
    end
  end

  test "a rejected movement insert rolls back HP, inventory, receipt and dice before publication" do
    {id, pid} = exploring([gate(:ready, drink("mayor"))])
    {:ok, recorder} = RollLog.start()

    try do
      assert :ok = Game.resume(pid)
      assert_receive {:ready, _}, 2_000
      assert :ok = Game.pause(pid)
      w = Game.world(pid)
      state = :sys.get_state(pid)
      events = Games.list_events(id)
      Phoenix.PubSub.subscribe(Dragonex.PubSub, Persistence.topic(id))
      ref = make_ref()
      roller = fn 4 -> 2 end
      log = RollLog.for_tool(%RollLog{recorder: recorder, base: roller}, ref)

      deps = %{
        state: ExAgent.Session.SharedState.new(state.session, "Sira"),
        beat: %{game_id: id, turn_id: state.busy.turn_id},
        beat_owner: state.busy.pid,
        tool_commit: %{id: ref, key: {"use_potion", %{"who" => "Sira", "item" => "mayor"}}},
        roll_log: log
      }

      {:ok, _, change} = Actions.use_potion(w, "Sira", "mayor", nil, roller, log)
      assert [%{total: 12}] = RollLog.pending(log)
      # Sandbox rolls back the constraint, even if an assertion fails.
      Ecto.Adapters.SQL.query!(
        Repo,
        "ALTER TABLE game_events ADD CONSTRAINT reject_potion_movement CHECK (game_id <> #{id} OR payload->>'operation' IS DISTINCT FROM 'consume')",
        []
      )

      assert {:error, :persistence_failed} = Game.commit_rule_change(pid, deps, change)
      assert w == Game.world(pid)
      assert w == Games.load_world(Games.get_game(id))
      assert events == Games.list_events(id)
      refute_received {:game_updated, ^id}
      refute_received {:dice_group, ^id, _}

      Ecto.Adapters.SQL.query!(
        Repo,
        "ALTER TABLE game_events DROP CONSTRAINT reject_potion_movement",
        []
      )

      assert {:ok, paid} = Game.commit_rule_change(pid, deps, change)
      assert paid.characters["Sira"].hp == 13
      assert [%{qty: 1}] = paid.characters["Sira"].inventory
      assert [%{"name" => "use_potion"}] = paid.actor_checkpoint["tools"]
      assert_receive {:dice_group, ^id, %{total: 12}}
      assert_receive {:game_updated, ^id}
      refute_received {:game_updated, ^id}
    after
      Game.Supervisor.stop_game(id)
      RollLog.stop(recorder)
    end
  end

  test "a live grant, a spell, Font of Magic and a potion survive a restart mid-turn together" do
    cleric =
      Character.new(
        name: "Cora",
        class: "cleric",
        hp: 12,
        max_hp: 12,
        wis: 16,
        spells: [Spells.to_character_spell(Spells.get("cure wounds"), :wis)]
      )

    sorcerer =
      Character.new(
        name: "Sira",
        class: "sorcerer",
        level: 2,
        hp: 1,
        max_hp: 24,
        sorcery_points: 2
      )

    enemy = Character.new(name: "Ogro", side: "enemy", hp: 40, max_hp: 40)

    {:ok, game} =
      Games.create_game(
        title: "La poción del puente",
        roster: [{cleric, :human}, {sorcerer, :human}, {enemy, :ai}]
      )

    id = game.id
    {:ok, w} = World.begin_combat(["Ogro", "Cora", "Sira"]).(Games.load_world(game))
    {:ok, w} = World.set_current_combatant("Ogro").(w)
    {:ok, _} = Games.save_state(id, w, "dm", w.round, :paused)

    grant =
      tool_calls([
        call("grant_item", %{
          "who" => "Sira",
          "item" => "Poción de curación",
          "quantity" => 2,
          "source" => "alforja"
        })
      ])

    spell =
      tool_calls([
        call("cast_spell", %{"caster" => "Cora", "spell" => "cure wounds", "target" => "Sira"})
      ])

    convert = tool_calls([call("create_spell_slot", %{"who" => "Sira", "level" => 1})])

    script = [
      gate(:grant, grant),
      gate(:granted, narration("El ogro se vuelve hacia el puente.")),
      spell,
      narration("La herida de Sira empieza a cerrarse."),
      gate(:convert, convert),
      gate(:drink, drink("healing potion")),
      gate(:paid, narration("Sira apura el frasco."))
    ]

    {:ok, pid} = Game.ensure_started(id, model: %Test{script: script}, roller: fn _ -> 1 end)

    try do
      assert :ok = Game.resume(pid)
      assert_receive {:grant, run}, 2_000
      Phoenix.PubSub.subscribe(Dragonex.PubSub, Persistence.topic(id))
      send(run, :proceed)
      assert_receive {:game_updated, ^id}, 1_000
      assert [%Item{qty: 2}] = Game.world(pid).characters["Sira"].inventory
      assert_receive {:granted, run}, 2_000
      assert Games.load_world(Games.get_game(id)) == Game.world(pid)
      Phoenix.PubSub.unsubscribe(Dragonex.PubSub, Persistence.topic(id))
      send(run, :proceed)
      assert :ok = Game.await(pid, &(&1.current == "Cora" and &1.status == :waiting))
      assert {:ok, :resolving} = Game.declare(pid, "Cora", "Lanzo Curar heridas sobre Sira.")
      assert :ok = Game.await(pid, &(&1.current == "Sira" and &1.status == :waiting))

      assert {:ok, :resolving} =
               Game.declare(
                 pid,
                 "Sira",
                 "Convierto dos puntos en una casilla y bebo una poción de curación."
               )

      assert_receive {:convert, run}, 2_000
      Phoenix.PubSub.subscribe(Dragonex.PubSub, Persistence.topic(id))
      send(run, :proceed)
      assert_receive {:game_updated, ^id}, 1_000
      assert Game.world(pid).characters["Sira"].sorcery_points == 0
      assert_receive {:drink, run}, 2_000
      assert Games.load_world(Games.get_game(id)) == Game.world(pid)
      refute_received {:dice_group, ^id, _}
      send(run, :proceed)
      assert_receive {:dice_group, ^id, %{kind: :heal, dice: [[4, 1], [4, 1]], total: 4}}, 1_000
      assert_receive {:game_updated, ^id}, 1_000
      assert_receive {:paid, _}, 2_000
      assert :ok = Game.pause(pid)
      saved = Game.world(pid)
      assert saved.characters["Sira"].hp == 9
      assert [%Item{name: "Poción de curación", qty: 1}] = saved.characters["Sira"].inventory
      assert saved.spell_slots["Cora"] == %{1 => 1}
      assert saved.spell_slots["Sira"] == %{1 => 4}
      assert saved.turn_state["Cora"]["action"]
      assert %{"action" => true, "bonus" => true} = saved.turn_state["Sira"]
      assert saved == Games.load_world(Games.get_game(id))

      assert saved ==
               saved |> Codec.encode() |> Jason.encode!() |> Jason.decode!() |> Codec.decode()

      events = Games.list_events(id)
      assert [found, used] = movements(events)
      assert found.payload["source"] == "alforja"
      assert found.payload["balance_after"] == 2

      assert %{
               "operation" => "consume",
               "balance_before" => 2,
               "balance_after" => 1,
               "healed" => 4
             } = used.payload

      assert [_, potion] = dice(events)
      assert potion.payload["hp"] == [["Sira", 9, 24]]
      assert potion.payload["turn_id"] == used.payload["turn_id"]
      assert potion.payload["turn_id"] == saved.actor_checkpoint["turn_id"]

      owner = self()

      replayed = fn messages, _ ->
        send(
          owner,
          {:replayed,
           inspect(messages, limit: :infinity) =~ "Resultado ya aplicado antes del fallo"}
        )

        narration("Sira cierra el frasco y se incorpora.")
      end

      retry = [
        convert,
        drink("poción de curación", %{"target" => "self"}),
        replayed,
        gate(:next, narration("El ogro retrocede."))
      ]

      {:ok, reopened} =
        Game.restart(id, model: %Test{script: retry}, roller: fn _ -> flunk("duplicate roll") end)

      assert reopened != pid
      assert Game.world(reopened) == saved
      assert Games.list_events(id) == events
      assert :ok = Game.resume(reopened)
      assert_receive {:replayed, true}, 2_000
      assert_receive {:next, _}, 2_000
      assert :ok = Game.pause(reopened)
      assert Game.world(reopened).characters == saved.characters
      assert Game.world(reopened).spell_slots == saved.spell_slots
      assert dice(Games.list_events(id)) == dice(events)
      assert movements(Games.list_events(id)) == movements(events)
      refute_received {:dice_group, ^id, _}
    after
      Dragonex.Game.Supervisor.stop_game(id)
    end
  end

  test "potion chronicle note localizes canonical English stack names to the table locale" do
    before =
      World.new()
      |> then(fn w ->
        {:ok, w} =
          World.add_character(
            Character.new(
              name: "Lyra",
              hp: 5,
              max_hp: 8,
              inventory: [%Item{name: "Potion of Healing", qty: 1, kind: :consumable}]
            )
          ).(w)

        w
      end)

    after_world =
      before
      |> put_in([Access.key!(:characters), "Lyra", Access.key!(:hp)], 8)
      |> put_in([Access.key!(:characters), "Lyra", Access.key!(:inventory)], [])

    deps = %{
      tool_commit: %{key: {"use_potion", %{"who" => "Lyra", "item" => "potion of healing"}}},
      beat: %{turn_id: "t1", round: 1, phase: :exploration}
    }

    assert [%{note: es_note}] =
             Dragonex.I18n.with_locale(:es, fn ->
               Dragonex.Game.InventoryMovement.notes(before, after_world, deps)
             end)

    assert es_note == "Lyra usa Poción de curación. Lyra recupera 3 PG. Quedan 0."

    assert [%{note: en_note}] =
             Dragonex.I18n.with_locale(:en, fn ->
               Dragonex.Game.InventoryMovement.notes(before, after_world, deps)
             end)

    assert en_note == "Lyra uses Potion of Healing. Lyra regains 3 HP. 0 left."
  end
end
