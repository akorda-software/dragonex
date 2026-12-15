defmodule Dragonex.FirstAidTest do
  use ExUnit.Case, async: true

  import Dragonex.Test.Harness
  alias Dragonex.{Actions, Character, Codec, DM, I18n, PCAgent, RollLog, Tools, World}
  alias Dragonex.Game.SessionState
  alias ExAgent.Session

  defp world do
    healer =
      Character.new(name: "Lyra", hp: 8, max_hp: 8, wis: 12, skill_proficiencies: ["medicine"])

    patient =
      Character.new(name: "Thane", hp: 0, max_hp: 10, death_saves: %{successes: 1, fails: 2})

    npc = Character.new(name: "Mara", side: "npc", hp: 7, max_hp: 7)
    World.new(characters: Map.new([healer, patient, npc], &{&1.name, &1}))
  end

  defp dice(20), do: 7
  defp dice(4), do: 2

  defp start_turn(w, actor) do
    session =
      start_session(
        world: w,
        policy: {Dragonex.TurnPolicy.WorldDriven, dm: "dm"},
        participants: [p(actor)]
      )

    {:ok, _} = Session.start(session)
    {session, %{deps: deps_for(session, actor, &dice/1)}}
  end

  test "Wisdom and trained Medicine reach exactly DC 10 and both dice reach the roll log" do
    w = world()
    {:ok, recorder} = RollLog.start()
    log = %RollLog{recorder: recorder, base: &dice/1}
    assert {:ok, msg, change} = Actions.first_aid(w, "Lyra", "Thane", &dice/1, log)
    assert msg =~ "Thane"

    assert [
             %{who: "Lyra", dice: [[20, 7]], total: 10, against: ["dc", 10], outcome: :success},
             %{who: "Thane", dice: [[4, 2]], total: 2}
           ] = RollLog.entries(recorder)

    assert {:ok, stable} = change.(w)
    assert stable.turn_state == w.turn_state
    assert stable.characters["Thane"].hp == 0
    assert stable.characters["Thane"].death_saves == %{successes: 3, fails: 0}
    assert stable.effect_expiries["Thane"]["stable_recovery"] == 7200

    untrained = put_in(w.characters["Lyra"].skill_proficiencies, [])
    assert {:ok, _, fail} = Actions.first_aid(untrained, "Lyra", "Thane", fn 20 -> 7 end)
    assert {:ok, ^untrained} = fail.(untrained)
  end

  test "success and failure both spend the healer's action, only on their initiative slot" do
    {:ok, w} = World.begin_combat(["Lyra", "Mara", "Thane"]).(world())
    assert {:error, _} = Actions.first_aid(w, "Mara", "Thane", fn _ -> flunk("off turn") end)

    for d20 <- [4, 7] do
      roller = fn
        20 -> d20
        4 -> 1
      end

      assert {:ok, _, aid} = Actions.first_aid(w, "Lyra", "Thane", roller)
      assert {:ok, next} = aid.(w)
      assert next.turn_state["Lyra"]["action"]
      refute next.turn_state["Lyra"]["bonus"]
      assert next.turn_state["Thane"] == w.turn_state["Thane"]
      assert World.stable?(next.characters["Thane"]) == (d20 == 7)
      assert {:error, _} = Actions.first_aid(next, "Lyra", "Thane", fn _ -> flunk("spent") end)
    end
  end

  test "invalid targets or healers never roll and prepared aid rechecks both on commit" do
    w = world()
    {:ok, _, aid} = Actions.first_aid(w, "Lyra", "Thane", &dice/1)

    for invalid <- [
          put_in(w.characters["Thane"].hp, 1),
          put_in(w.characters["Thane"].max_hp, 0),
          put_in(w.characters["Thane"].death_saves.successes, 3),
          put_in(w.characters["Thane"].death_saves.fails, 3),
          put_in(w.characters["Lyra"].hp, 0),
          put_in(w.characters["Lyra"].conditions, ["unconscious"])
        ] do
      assert {:error, _} =
               Actions.first_aid(invalid, "Lyra", "Thane", fn _ -> flunk("invalid") end)

      assert {:error, _} = aid.(invalid)
    end
  end

  test "the persisted 1d4 deadline fires once and the patient can take a turn again" do
    w = world()
    {:ok, _, aid} = Actions.first_aid(w, "Lyra", "Thane", &dice/1)
    {:ok, w} = aid.(w)
    {:ok, w} = World.advance_time(7199).(w)
    saved = w |> Codec.encode() |> Jason.encode!() |> Jason.decode!() |> Codec.decode()
    assert saved == w
    assert {:error, _} = World.validate_actor(saved, "Thane")
    {:ok, awake} = World.advance_time(1).(saved)
    assert awake.characters["Thane"].hp == 1
    assert awake.characters["Thane"].death_saves == %{successes: 0, fails: 0}
    assert :ok == World.validate_actor(awake, "Thane")
    {:ok, later} = World.advance_time(86400).(awake)
    assert later.characters["Thane"] == awake.characters["Thane"]
  end

  test "third death save starts a new timer; damage or healing cancels the previous one" do
    {:ok, stable} = World.stabilize("Thane", 1).(world())
    {:ok, damaged} = World.apply_damage("Thane", 1).(stable)
    {:ok, healed} = World.heal("Thane", 3).(stable)

    for w <- [damaged, healed] do
      refute w.effect_expiries["Thane"]["stable_recovery"]
      {:ok, later} = World.advance_time(3600).(w)
      assert later.characters["Thane"] == w.characters["Thane"]
    end

    w = put_in(damaged.characters["Thane"].death_saves.successes, 2)

    {:ok, _, save} =
      Actions.death_save(w, "Thane", fn
        20 -> 12
        4 -> 3
      end)

    {:ok, w} = save.(w)
    assert w.effect_expiries["Thane"]["stable_recovery"] == 10800
    {:ok, w} = World.advance_time(10800).(w)
    assert w.characters["Thane"].hp == 1
  end

  test "a stable bystander wakes during others' rests without receiving rest benefits" do
    for {kind, hours} <- [{"short", 1}, {"long", 4}] do
      {:ok, w} = World.stabilize("Thane", hours).(world())
      assert {:error, _} = Actions.rest_party(w, ["Lyra", "Thane"], kind, &dice/1)
      {:ok, _, rest} = Actions.rest_party(w, ["Lyra", "Mara"], kind, fn _ -> 1 end)
      {:ok, rested} = rest.(w)
      assert rested.characters["Thane"].hp == 1
      assert rested.rest_state["Thane"] == nil
      assert rested.elapsed_seconds == if(kind == "short", do: 3600, else: 28800)
    end
  end

  test "an ally that falls after preparing a party rest must still qualify at its start" do
    w = put_in(world().characters["Thane"].hp, 1)
    {:ok, _, rest} = Actions.rest_party(w, ["Lyra", "Thane"], "long", &dice/1)
    {:ok, fallen} = World.stabilize("Thane", 1).(world())
    assert {:error, _} = rest.(fallen)
  end

  test "old stable saves without a deadline get the same deadline on every load" do
    w = put_in(world().characters["Thane"].death_saves, %{successes: 3, fails: 0})
    saved = Codec.encode(w)

    for data <- [saved, Map.delete(saved, "effect_expiries")] do
      w = Codec.decode(data)
      assert w == Codec.decode(data)
      {:ok, before} = World.advance_time(14399).(w)
      assert before.characters["Thane"].hp == 0
      {:ok, after_wait} = World.advance_time(1).(before)
      assert after_wait.characters["Thane"].hp == 1
    end
  end

  test "each PC can give aid as themselves and the DM can use a controlled NPC" do
    for {actor, healer, other} <- [{"Lyra", "Lyra", "Mara"}, {"dm", "Mara", "Lyra"}] do
      {session, ctx} = start_turn(world(), actor)

      ctx =
        put_in(ctx.deps.roller, fn
          20 -> 18
          4 -> 1
        end)

      assert {:error, _} = Tools.first_aid(ctx, other, "Thane")
      assert {:ok, _} = Tools.first_aid(ctx, healer, "Thane")
      assert World.stable?(SessionState.world!(session).characters["Thane"])
    end
  end

  test "the DM's rejected Medicine checks direct it to first_aid for either actor mistake" do
    w = put_in(world().characters["Mara"].hp, 0)
    {_session, ctx} = start_turn(w, "dm")
    tool = Enum.find(DM.tools(), &(&1.name == "ability_check"))

    for actor <- ["Lyra", "Thane", "Mara"], locale <- [:es, :en] do
      I18n.put_locale(locale)

      assert_raise ExAgent.ModelRetry, ~r/first_aid/, fn ->
        tool.call.(ctx, %{"who" => actor, "ability" => "medicine", "dc" => 10})
      end
    end
  end

  test "TestModel can act on the PC instruction and stabilize the named ally" do
    w = world()
    {session, ctx} = start_turn(w, "Lyra")
    instruction = PCAgent.instruction("Lyra", w.characters["Lyra"], w)
    assert instruction =~ "first_aid"
    assert instruction =~ "Thane"
    assert DM.system_prompt() =~ "advance_time"

    script = [
      tool_calls([call("first_aid", %{"healer" => "Lyra", "target" => "Thane"})]),
      "He detenido la hemorragia."
    ]

    agent = ExAgent.new(model: %ExAgent.Models.Test{script: script}, tools: PCAgent.tools())
    assert {:ok, %{status: :succeeded}} = ExAgent.run(agent, instruction, deps: ctx.deps)
    assert World.stable?(SessionState.world!(session).characters["Thane"])
  end
end
