defmodule Dragonex.CombatEndClockTest do
  @moduledoc "El asalto en curso también consume sus 6 s al cerrar el combate."
  use ExUnit.Case, async: true

  alias Dragonex.{Archetypes, Monsters, World}

  defp world do
    Enum.reduce([Archetypes.fighter(), Monsters.goblin()], World.new(), fn c, w ->
      {:ok, w} = World.add_character(c).(w)
      w
    end)
  end

  test "un combate ganado en el primer asalto avanza 6 s" do
    {:ok, w} = World.begin_combat(["Thane", "goblin"]).(world())
    {:ok, w} = World.end_combat().(w)
    assert w.elapsed_seconds == 6
  end

  test "tres asaltos empezados son 18 s" do
    {:ok, w} = World.begin_combat(["Thane", "goblin"]).(world())
    {:ok, w} = World.next_round().(w)
    {:ok, w} = World.next_round().(w)
    {:ok, w} = World.end_combat().(w)
    assert w.elapsed_seconds == 18
  end

  test "cerrar fuera de combate no mueve el reloj" do
    {:ok, w} = World.end_combat().(world())
    assert w.elapsed_seconds == 0
  end
end
