defmodule Dragonex.WolfKnockdownTest do
  @moduledoc """
  SRD Wolf: a bite hit forces a DC 11 Strength save or the target is knocked
  prone (r11 F: the forest wolves never knocked anyone down). The prone
  creature stands at the start of its next turn.
  """
  use ExUnit.Case, async: true

  alias Dragonex.{Actions, Archetypes, Character, I18n, Monsters, World}

  setup do
    I18n.put_locale(:es)
    :ok
  end

  defp world(target \\ Archetypes.fighter()) do
    [target, Monsters.wolf(name: "Lobo")]
    |> Enum.reduce(World.new(phase: :combat), fn c, w ->
      {:ok, w} = World.add_character(c).(w)
      w
    end)
    |> then(fn w ->
      {:ok, w} = World.set_current_combatant("Lobo").(w)
      w
    end)
  end

  # d20 rolls come from the queue in order; every other die rolls 1.
  defp roller(d20s) do
    {:ok, pid} = Agent.start_link(fn -> d20s end)

    fn
      20 -> Agent.get_and_update(pid, fn [h | t] -> {h, t} end)
      _ -> 1
    end
  end

  defp prone?(w, name), do: "prone" in Character.condition_names(w.characters[name])

  test "a bite hit and a failed Strength save knock the target prone" do
    w = world()
    assert {:ok, msg, change} = Actions.attack(w, "Lobo", "Thane", "bite", roller([18, 2]))
    assert msg =~ "Thane cae derribado"
    assert msg =~ "CD 11"
    {:ok, w} = change.(w)
    assert prone?(w, "Thane")

    # He stands up when his own turn starts.
    {:ok, w} = World.next_round().(w)
    {:ok, w} = World.set_current_combatant("Thane").(w)
    refute prone?(w, "Thane")
  end

  test "a successful save keeps the target standing" do
    w = world()
    assert {:ok, msg, change} = Actions.attack(w, "Lobo", "Thane", "bite", roller([18, 15]))
    assert msg =~ "Thane resiste el derribo"
    {:ok, w} = change.(w)
    refute prone?(w, "Thane")
  end

  test "a bite that drops the target rolls no save (r15 F #33-35)" do
    w = world()
    w = put_in(w.characters["Thane"].hp, 2)
    assert {:ok, msg, change} = Actions.attack(w, "Lobo", "Thane", "bite", roller([18, 2]))
    refute msg =~ "derrib"
    refute msg =~ "CD 11"
    {:ok, w} = change.(w)
    assert w.characters["Thane"].hp == 0
  end

  test "a miss rolls no save" do
    w = world()
    assert {:ok, msg, change} = Actions.attack(w, "Lobo", "Thane", "bite", roller([2]))
    refute msg =~ "derrib"
    {:ok, w} = change.(w)
    refute prone?(w, "Thane")
  end

  test "other creatures' bites do not knock down" do
    w =
      [Archetypes.fighter(), Monsters.giant_rat(name: "Rata")]
      |> Enum.reduce(World.new(phase: :combat), fn c, w ->
        {:ok, w} = World.add_character(c).(w)
        w
      end)

    {:ok, w} = World.set_current_combatant("Rata").(w)
    assert {:ok, msg, _} = Actions.attack(w, "Rata", "Thane", "bite", roller([18, 2]))
    refute msg =~ "derrib"
  end
end
