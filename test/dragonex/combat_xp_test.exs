defmodule Dragonex.CombatXpTest do
  @moduledoc "El motor paga la XP SRD de los hostiles vencidos al cerrar el combate."
  use ExUnit.Case, async: true

  alias Dragonex.{Archetypes, Monsters, World}
  alias Dragonex.Rules.CombatXp

  defp world(extra) do
    Enum.reduce([Archetypes.fighter(), Archetypes.wizard() | extra], World.new(), fn c, w ->
      {:ok, w} = World.add_character(c).(w)
      w
    end)
  end

  defp down(w, name), do: put_in(w.characters[name].hp, 0)

  test "dos goblins y un orco vencidos: 200 XP, 100 por PJ" do
    w =
      world([
        %{Monsters.goblin() | name: "Goblin tuerto"},
        %{Monsters.goblin() | name: "Goblin flaco"},
        %{Monsters.orc() | name: "Orco"}
      ])

    {:ok, w} =
      World.begin_combat(["Thane", "Lyra", "Goblin tuerto", "Goblin flaco", "Orco"]).(w)

    w = w |> down("Goblin tuerto") |> down("Goblin flaco") |> down("Orco")
    pcs = Enum.sort(["Thane", "Lyra"])
    assert %{total: 200, each: 100, pcs: ^pcs} = CombatXp.award(w)

    {:ok, w} = World.end_combat().(w)
    assert w.characters["Thane"].xp == 100
    assert w.characters["Lyra"].xp == 100
    assert w.phase == :exploration

    # Cerrar otra vez (ya en exploración) no paga dos veces.
    {:ok, w} = World.end_combat().(w)
    assert w.characters["Thane"].xp == 100
  end

  test "un hostil vivo, un maniquí o una criatura custom no dan XP" do
    dummy = Monsters.training_dummy(name: "Maniquí")
    custom = %{Monsters.goblin() | name: "Sombra", max_hp: 99}
    w = world([Monsters.goblin(), dummy, custom])
    {:ok, w} = World.begin_combat(["Thane", "Lyra", "goblin", "Maniquí", "Sombra"]).(w)
    w = w |> down("Maniquí") |> down("Sombra")
    assert CombatXp.award(w) == nil
    {:ok, w} = World.end_combat().(w)
    assert w.characters["Thane"].xp == 0
  end

  test "la nota dice quién puede subir de nivel" do
    w = world([Monsters.ogre()])
    w = put_in(w.characters["Thane"].xp, 100)
    {:ok, w} = World.begin_combat(["Thane", "Lyra", "ogre"]).(w)
    w = down(w, "ogre")
    award = CombatXp.award(w)
    {:ok, after_w} = World.end_combat().(w)
    note = CombatXp.note(award, after_w)
    assert note =~ "450 XP"
    assert note =~ "225 XP para cada PJ"
    assert note =~ "Pueden subir de nivel: Thane."
  end

  test "un PJ muerto no cobra XP; uno caído pero vivo sí (r11 forest)" do
    w = world([%{Monsters.orc() | name: "Orco"}])
    {:ok, w} = World.begin_combat(["Thane", "Lyra", "Orco"]).(w)

    w =
      w
      |> down("Orco")
      |> down("Lyra")
      |> put_in([Access.key(:characters), "Lyra", Access.key(:death_saves)], %{
        successes: 0,
        fails: 3
      })

    assert %{total: 100, each: 100, pcs: ["Thane"]} = CombatXp.award(w)

    w = put_in(w.characters["Lyra"].death_saves, %{successes: 0, fails: 2})
    assert %{each: 50, pcs: ["Lyra", "Thane"]} = CombatXp.award(w)
  end
end
