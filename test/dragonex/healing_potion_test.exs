defmodule Dragonex.HealingPotionTest do
  use ExUnit.Case, async: true
  import Dragonex.Test.Harness

  alias Dragonex.{Actions, Brief, Character, DM, I18n, Item, PCAgent, RollLog, Tools, World}
  alias Dragonex.Game.{InventoryMovement, SessionState}
  alias ExAgent.Session

  defp world(stock) do
    actor = Character.new(name: "Ana", hp: 3, max_hp: 80, inventory: stock)
    ally = Character.new(name: "Ada", hp: 0, max_hp: 9, death_saves: %{successes: 1, fails: 2})
    enemy = Character.new(name: "Ogro", hp: 7, max_hp: 20, side: "enemy")
    World.new(characters: Map.new([actor, ally, enemy], &{&1.name, &1}))
  end

  defp item(name, qty \\ 1, kind \\ :gear), do: %Item{name: name, qty: qty, kind: kind}
  defp no_roll(_), do: flunk("rejected action rolled dice")

  for {stock, request, dice, count, bonus} <- [
        {"Poción de curación", "healing potion", "2d4+2", 2, 2},
        {"potion of greater healing", "MAYOR", "4d4+4", 4, 4},
        {"pocion superior de curacion", "superior healing potion", "8d4+8", 8, 8},
        {"Supreme Healing Potion", "poción de curación suprema", "10d4+20", 10, 20}
      ] do
    test "#{stock} rolls #{dice}, spends one and leaves exploration without a turn cost" do
      w = world([item(unquote(stock), 2), item("mapa")])
      roller = fn 4 -> 3 end
      {:ok, recorder} = RollLog.start()
      log = %RollLog{recorder: recorder, base: roller}

      assert {:ok, _, change} =
               Actions.use_potion(w, "Ana", unquote(request), nil, roller, log)

      assert {:ok, paid} = change.(w)
      assert [entry] = RollLog.entries(recorder)
      RollLog.stop(recorder)
      assert entry.kind == :heal
      assert entry.reason =~ unquote(dice)
      assert entry.dice == List.duplicate([4, 3], unquote(count))
      assert entry.total == unquote(count) * 3 + unquote(bonus)
      assert paid.characters["Ana"].hp == 3 + entry.total
      assert paid.characters["Ana"].inventory == [item(unquote(stock)), item("mapa")]
      assert paid.turn_state == %{}
      assert paid.turn_owner == nil
      assert {:error, _} = change.(paid)
    end
  end

  test "one combat action revives a dying or stable ally, clearing the death ledger and timer" do
    w = world([item("potion of healing", 1, :consumable)])
    {:ok, stable} = World.stabilize("Ada", 3).(w)
    assert get_in(stable.effect_expiries, ["Ada", "stable_recovery"])

    for before <- [w, stable] do
      {:ok, w} = World.begin_combat(["Ana", "Ogro", "Ada"]).(before)
      {:ok, w} = World.set_current_combatant("Ana").(w)
      {:ok, _, change} = Actions.use_potion(w, "Ana", "poción de curación", "Ada", fn 4 -> 4 end)
      assert {:ok, paid} = change.(w)
      assert paid.characters["Ana"].hp == 3
      assert paid.characters["Ana"].inventory == []
      assert paid.characters["Ada"].hp == 9
      assert paid.characters["Ada"].death_saves == %{successes: 0, fails: 0}
      refute get_in(paid.effect_expiries, ["Ada", "stable_recovery"])
      assert paid.turn_state["Ana"]["action"]
      refute paid.turn_state["Ana"]["bonus"]
      assert paid.turn_state["Ada"] == w.turn_state["Ada"]

      assert {:error, message} =
               Actions.use_potion(paid, "Ana", "healing potion", "self", &no_roll/1)

      assert Dragonex.TurnBudget.spent?(message)
    end
  end

  test "invalid stock, target and actor never roll, and a prepared use rejects stale sheets" do
    w = world([item("poción de curación")])
    dead = put_in(w.characters["Ada"].death_saves.fails, 3)
    absent = %{w | absent_characters: %{"Ada" => "ausente"}}
    down = put_in(w.characters["Ana"].hp, 0)
    other_turn = %{w | phase: :combat, current_combatant: "Ogro"}
    reaction = %{w | phase: :combat, current_combatant: "Ana", turn_kind: "reaction"}

    for {state, target} <- [
          {w, "Ogro"},
          {w, "nadie"},
          {dead, "Ada"},
          {absent, "Ada"},
          {down, "self"},
          {other_turn, "self"},
          {reaction, "self"}
        ] do
      assert {:error, _} = Actions.use_potion(state, "Ana", "healing potion", target, &no_roll/1)
    end

    for stock <- [
          [],
          [item("poción de curación", 0)],
          [item("potion of healing", 1, :weapon)],
          [item("poción de curación mayor")],
          [item("empty healing potion")]
        ] do
      assert {:error, message} =
               Actions.use_potion(world(stock), "Ana", "healing potion", nil, &no_roll/1)

      assert message =~ "no tiene"
    end

    assert {:error, _} = Actions.use_potion(w, "Ana", "2d100+5", nil, &no_roll/1)
    {:ok, _, change} = Actions.use_potion(w, "Ana", "healing potion", "Ada", fn _ -> 2 end)
    assert {:error, _} = change.(dead)
    assert {:error, _} = change.(put_in(w.characters["Ana"].inventory, []))
  end

  test "the movement aggregates aliases and reports actual HP gained after the cap" do
    w = world([item("Poción curativa"), item("healing potion", 2)])
    {:ok, _, change} = Actions.use_potion(w, "Ana", "potion of healing", "Ada", fn 4 -> 4 end)
    {:ok, paid} = change.(w)
    args = %{"who" => "Ana", "item" => "potion of healing", "target" => "Ada"}
    deps = %{tool_commit: %{key: {"use_potion", args}}}

    I18n.with_locale(:en, fn ->
      assert [movement] = InventoryMovement.notes(w, paid, deps)
      assert %{quantity: 1, balance_before: 3, balance_after: 2, healed: 9} = movement
      assert movement.note =~ "Ada regains 9 HP"
      assert movement.item == "Poción curativa"
      assert Dragonex.Heroes.Translations.item_kind(:consumable) == "consumable"
    end)

    assert InventoryMovement.notes(nil, paid, deps) == []
    assert InventoryMovement.notes(paid, paid, deps) == []
  end

  test "the localized brief label resolves the same stack and a defeated monster stays dead" do
    w = world([item("potion of greater healing")])
    label = "Poción de curación mayor (potion of greater healing)"
    assert Brief.world_brief(w, "Ana") =~ label
    assert {:ok, _, _} = Actions.use_potion(w, "Ana", label, "SELF", fn 4 -> 1 end)

    w = put_in(w.characters["Ogro"].inventory, [item("potion of healing")])
    w = put_in(w.characters["Ada"].side, "enemy")
    assert {:error, _} = Actions.use_potion(w, "Ogro", "healing potion", "Ada", &no_roll/1)
  end

  test "DM and PCs can only spend the inventory of actors they control" do
    w = world([item("poción de curación")])
    w = put_in(w.characters["Ogro"].inventory, [item("potion of healing")])

    session =
      start_session(
        world: w,
        policy: {Dragonex.TurnPolicy.WorldDriven, dm: "dm"},
        participants: [p("dm"), p("Ana"), p("Ada")]
      )

    assert {:ok, "dm"} = Session.start(session)
    ctx = %{deps: deps_for(session, "dm", fn 4 -> 1 end)}

    for tools <- [DM.tools(), PCAgent.tools()] do
      tool = Enum.find(tools, &(&1.name == "use_potion"))

      assert {:ok, _} =
               ExAgent.Tool.validate_args(tool, %{"who" => "Ana", "item" => "healing potion"})

      assert tool.parameters_json_schema.properties["target"].type == ["string", "null"]
    end

    assert Brief.world_brief(w, "Ana") =~ "×1 (use_potion)"
    assert {:error, _} = Tools.use_potion(ctx, "Ana", "healing potion")
    assert {:ok, _} = Tools.use_potion(ctx, "Ogro", "healing potion", "self")
    assert {:ok, "Ana"} = Session.handoff(session, "Ana")
    pc = %{deps: deps_for(session, "Ana", fn 4 -> 1 end)}
    assert {:error, _} = Tools.use_potion(pc, "Ogro", "healing potion")
    assert {:ok, _} = Tools.use_potion(pc, "Ana", "healing potion")
    after_world = SessionState.world!(session)
    assert after_world.characters["Ana"].hp == 7
    assert after_world.characters["Ogro"].hp == 11
    refute Brief.world_brief(after_world, "Ana") =~ "use_potion"
  end
end
