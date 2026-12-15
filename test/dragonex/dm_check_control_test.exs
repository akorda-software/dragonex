defmodule Dragonex.DMCheckControlTest do
  @moduledoc """
  Outside combat the DM calls for a PC's check (Stealth past the rats); in
  combat each PC rolls in its own turn. A rejected PC actor must not send the
  DM to spawn_monster, and prose SRD names must reach the bestiary.
  """
  use ExUnit.Case, async: false
  import Dragonex.Test.Harness
  alias Dragonex.{Archetypes, Character, DM, I18n, Monsters, World}
  alias ExAgent.Session

  setup do
    I18n.put_locale(:es)
    on_exit(fn -> I18n.put_locale(:es) end)
  end

  defp world(extra \\ []) do
    Enum.reduce([Archetypes.fighter(), Archetypes.wizard() | extra], World.new(), fn c, w ->
      {:ok, w} = World.add_character(c).(w)
      w
    end)
  end

  defp dm_tool(w, name) do
    session =
      start_session(
        world: w,
        policy: {Dragonex.TurnPolicy.WorldDriven, dm: "dm"},
        participants: [p("dm"), p("Thane"), p("Lyra")]
      )

    {:ok, _} = Session.start(session)
    ctx = %{deps: deps_for(session, "dm", fn _ -> 12 end)}
    {ctx, Enum.find(DM.tools(), &(&1.name == name))}
  end

  test "the DM rolls a PC's Stealth check in exploration" do
    {ctx, tool} = dm_tool(world(), "ability_check")
    assert {:ok, msg} = tool.call.(ctx, %{"who" => "Lyra", "ability" => "stealth", "dc" => 10})
    assert msg =~ "Lyra"
  end

  test "a bare ability with a trained skill is bounced once with the options, then rolls" do
    {ctx, tool} = dm_tool(world(), "ability_check")
    {:ok, recorder} = Dragonex.RollLog.start()

    ctx =
      put_in(ctx, [:deps, :roll_log], %Dragonex.RollLog{recorder: recorder, base: fn _ -> 12 end})

    args = %{"who" => "Thane", "ability" => "str", "dc" => 10}

    error = assert_raise ExAgent.ModelRetry, fn -> tool.call.(ctx, args) end
    assert error.message =~ "Thane es competente en athletics (str)"

    assert {:ok, msg} = tool.call.(ctx, args)
    assert msg =~ "Thane"

    # No trained skill on CON: a bare check rolls straight away.
    assert {:ok, _} = tool.call.(ctx, %{"who" => "Lyra", "ability" => "con", "dc" => 10})
  end

  test "make_attack with a known cantrip casts that cantrip" do
    goblin = Character.new(name: "goblin", class: "m", hp: 7, max_hp: 7, ac: 13, side: "enemy")
    {:ok, w} = World.begin_combat(["Lyra", "goblin"]).(world([goblin]))
    {ctx, tool} = dm_tool(w, "make_attack")
    ctx = %{deps: deps_for(ctx.deps.state.session, "Lyra", fn _ -> 15 end)}

    assert {:ok, msg} =
             tool.call.(ctx, %{
               "attacker" => "Lyra",
               "target" => "goblin",
               "weapon" => "firebolt",
               "mode" => "normal"
             })

    assert msg =~ "Lyra conjura"
  end

  test "in combat the DM cannot roll a PC's check, and is not told to spawn monsters" do
    rat = Character.new(name: "rata", class: "m", hp: 7, max_hp: 7, side: "enemy")
    {:ok, w} = World.begin_combat(["Thane", "Lyra", "rata"]).(world([rat]))
    {ctx, tool} = dm_tool(w, "ability_check")

    error =
      assert_raise ExAgent.ModelRetry, fn ->
        tool.call.(ctx, %{"who" => "Lyra", "ability" => "stealth", "dc" => 10})
      end

    assert error.message =~ "RECHAZADO"
  end

  test "a PC actor rejection with no creatures does not point at spawn_monster" do
    {ctx, tool} = dm_tool(world(), "make_attack")

    error =
      assert_raise ExAgent.ModelRetry, fn ->
        tool.call.(ctx, %{
          "attacker" => "Thane",
          "target" => "Lyra",
          "weapon" => "longsword",
          "mode" => "normal"
        })
      end

    assert error.message =~ "Thane es un PJ"
    refute error.message =~ "spawn_monster"
  end

  test "the bestiary accepts prose SRD names" do
    for kind <- ["giant rat", "Giant Rat", "giant-rat", "giant_rat"] do
      assert is_function(Monsters.get(kind), 1), kind
    end

    assert Monsters.get("dragon of doom") == nil
  end

  test "a monster striking a dying PC while another PC fights is bounced once (r11 F #275)" do
    goblin = Monsters.goblin(name: "goblin")
    {:ok, w} = World.begin_combat(["goblin", "Lyra", "Thane"]).(world([goblin]))
    w = put_in(w.characters["Thane"].hp, 0)
    {:ok, w} = World.set_current_combatant("goblin").(w)
    {ctx, tool} = dm_tool(w, "make_attack")
    {:ok, recorder} = Dragonex.RollLog.start()

    ctx =
      put_in(ctx, [:deps, :roll_log], %Dragonex.RollLog{recorder: recorder, base: fn _ -> 12 end})

    args = %{
      "attacker" => "goblin",
      "target" => "Thane",
      "weapon" => "scimitar",
      "mode" => "normal"
    }

    error = assert_raise ExAgent.ModelRetry, fn -> tool.call.(ctx, args) end
    assert error.message =~ "Thane está caído y Lyra sigue en pie"

    assert {:ok, _} = tool.call.(ctx, args)
  end
end
