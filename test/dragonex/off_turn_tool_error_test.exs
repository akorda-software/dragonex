defmodule Dragonex.OffTurnToolErrorTest do
  @moduledoc """
  Acting out of initiative order is a rule outcome, not a malformed argument:
  the tool reports it as a tool error so the model can close its beat instead
  of spending argument retries until the turn fails.
  """
  use ExUnit.Case, async: false
  import Dragonex.Test.Harness
  alias Dragonex.{Archetypes, Character, DM, I18n, TurnBudget, World}
  alias ExAgent.Session
  alias ExAgent.Session.SharedState

  setup do
    on_exit(fn -> I18n.put_locale(:es) end)
  end

  test "the off-turn rejection is recognised in both locales, and nothing else is" do
    for locale <- [:es, :en] do
      I18n.put_locale(locale)
      {:error, message} = TurnBudget.check(combat_world(), "rata", :attack)
      assert TurnBudget.off_turn?(message)
    end

    refute TurnBudget.off_turn?("no existe el objetivo: rata")
    refute TurnBudget.off_turn?(nil)
  end

  test "a DM attack with a creature on a player's slot is a tool error, not a retry" do
    I18n.put_locale(:es)
    world = combat_world()

    session =
      start_session(
        world: world,
        policy: {Dragonex.TurnPolicy.WorldDriven, dm: "dm"},
        participants: [p("dm"), p("Vex")]
      )

    {:ok, _} = Session.start(session)
    ctx = %{deps: %{state: SharedState.new(session, "dm"), roller: fn _sides -> 10 end}}
    tool = Enum.find(DM.tools(), &(&1.name == "make_attack"))

    args = %{"attacker" => "rata", "target" => "Vex", "weapon" => "mordisco", "mode" => "normal"}
    assert {:tool_error, message} = tool.call.(ctx, args)
    assert message =~ "ahora le toca a Vex"
  end

  test "an action already spent is recognised in both locales" do
    for locale <- [:es, :en] do
      I18n.put_locale(locale)
      world = %{combat_world() | turn_state: %{"Vex" => %{"action" => true}}}
      assert {:error, message} = TurnBudget.check(world, "Vex", :attack)
      assert TurnBudget.spent?(message), message
      refute TurnBudget.off_turn?(message)
    end

    refute TurnBudget.spent?("no existe el objetivo: rata")
  end

  test "a role rejection (a PC resolver spawning a creature) is a tool error, not a retry" do
    I18n.put_locale(:es)

    session =
      start_session(
        world: combat_world(),
        policy: {Dragonex.TurnPolicy.WorldDriven, dm: "dm"},
        participants: [p("dm"), p("Vex")]
      )

    {:ok, _} = Session.start(session)
    ctx = %{deps: %{state: SharedState.new(session, "Vex"), roller: fn _sides -> 10 end}}
    tool = Enum.find(DM.tools(), &(&1.name == "spawn_monster"))

    assert {:tool_error, message} = tool.call.(ctx, %{"kind" => "goblin", "name" => "Goblin"})
    assert message =~ "RECHAZADO — solo el DM"
  end

  defp combat_world do
    rat = Character.new(name: "rata", class: "m", hp: 7, max_hp: 7, dex: 3, side: "enemy")

    world =
      World.new()
      |> then_apply(World.add_character(Archetypes.rogue()))
      |> then_apply(World.add_character(rat))

    {:ok, world} = World.begin_combat(["Vex", "rata"]).(world)
    world
  end

  defp then_apply(world, change) do
    {:ok, world} = change.(world)
    world
  end
end
