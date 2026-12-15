defmodule Dragonex.DodgeTest do
  @moduledoc """
  Esquivar (acción 5e): gasta la acción; hasta el inicio del siguiente turno
  del que esquiva, los ataques contra él tienen desventaja y sus salvaciones
  de DES, ventaja. Se barre al empezar su turno nuevo y al cerrar el combate.
  """
  use ExUnit.Case, async: true

  alias Dragonex.{Actions, Archetypes, Monsters, World}
  alias Dragonex.Rules.Conditions

  defp world do
    [Archetypes.fighter(), Monsters.goblin(name: "Goblin")]
    |> Enum.reduce(World.new(phase: :combat), fn c, w ->
      {:ok, w} = World.add_character(c).(w)
      w
    end)
  end

  defp turn!(w, name) do
    {:ok, w} = World.set_current_combatant(name).(w)
    w
  end

  defp dodge!(w, who) do
    assert {:ok, msg, change} = Actions.dodge(w, who)
    assert msg =~ "Esquivar"
    {:ok, w} = change.(w)
    w
  end

  test "los ataques contra quien esquiva tienen desventaja y su DES, ventaja" do
    w = world() |> turn!("Thane") |> dodge!("Thane")
    thane = w.characters["Thane"]
    goblin = w.characters["Goblin"]

    assert Conditions.dodging?(thane)
    assert Conditions.attack_mode(goblin, thane) == :disadvantage
    assert Conditions.save_mode(thane, :dex) == {:roll, :advantage}
    assert Conditions.save_mode(thane, :wis) == {:roll, :normal}
  end

  test "gasta la acción: no puede esquivar dos veces ni atacar después" do
    w = world() |> turn!("Thane") |> dodge!("Thane")
    assert {:error, _} = Actions.dodge(w, "Thane")
  end

  test "dura hasta el inicio de su siguiente turno y muere con el combate" do
    w = world() |> turn!("Thane") |> dodge!("Thane")
    w = turn!(w, "Goblin")
    assert Conditions.dodging?(w.characters["Thane"])

    {:ok, w} = World.next_round().(w)
    w = turn!(w, "Thane")
    refute Conditions.dodging?(w.characters["Thane"])

    w = dodge!(w, "Thane")
    {:ok, w} = World.end_combat().(w)
    refute "dodging" in Dragonex.Character.condition_names(w.characters["Thane"])
  end

  test "caído no esquiva y fuera de combate no tiene efecto" do
    w = world() |> turn!("Thane") |> dodge!("Thane")
    down = put_in(w.characters["Thane"].hp, 0)
    refute Conditions.dodging?(down.characters["Thane"])

    {:ok, calm} = World.end_combat().(world())
    assert {:error, msg} = Actions.dodge(calm, "Thane")
    assert msg =~ "combate"
  end
end
