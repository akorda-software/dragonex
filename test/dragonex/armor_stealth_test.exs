defmodule Dragonex.ArmorStealthTest do
  # 5e: chain mail, scale mail and similar armour impose disadvantage on
  # Dexterity (Stealth) checks. r4 audit: Thane sneaked in chain mail normally.
  use ExUnit.Case, async: true

  alias Dragonex.{Actions, Archetypes, World}
  alias Dragonex.Rules.Conditions

  defp world(c), do: World.new(characters: %{c.name => c}, phase: :exploration)

  # Each call pops the next scripted d20.
  defp roller(rolls) do
    {:ok, agent} = Agent.start_link(fn -> rolls end)
    fn _sides -> Agent.get_and_update(agent, fn [h | t] -> {h, t} end) end
  end

  test "Stealth in chain mail rolls with disadvantage; other checks do not" do
    thane = Archetypes.fighter()
    assert Conditions.noisy_armor?(thane)
    assert Conditions.check_mode(thane, :dex, :normal, skill: "stealth") == :disadvantage
    assert Conditions.check_mode(thane, :dex, :normal, skill: "acrobatics") == :normal
    assert Conditions.check_mode(thane, :dex, :advantage, skill: "stealth") == :normal

    assert {:ok, msg, _} =
             Actions.check(world(thane), "Thane", "stealth", 10, false, roller([18, 4]))

    assert msg =~ "(desventaja): 1d20(4)"
    assert msg =~ "fallo"
  end

  test "light armour does not hinder Stealth" do
    vex = Archetypes.rogue()
    refute Conditions.noisy_armor?(vex)
    assert Conditions.check_mode(vex, :dex, :normal, skill: "stealth") == :normal
  end
end
