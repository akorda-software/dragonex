defmodule Dragonex.ConsumablesTest do
  @moduledoc "Las flechas se gastan y el arma arrojada deja la mano."
  use ExUnit.Case, async: true

  alias Dragonex.{Actions, Archetypes, Item, Monsters, World}

  defp world(vex) do
    Enum.reduce([vex, Monsters.goblin()], World.new(), fn c, w ->
      {:ok, w} = World.add_character(c).(w)
      w
    end)
  end

  defp roller(_sides), do: 10
  defp qty(c, name), do: Enum.find_value(c.inventory, 0, &(&1.name == name && &1.qty))

  test "cada disparo de arco gasta una flecha y el mensaje dice cuántas quedan" do
    w = world(Archetypes.rogue())
    {:ok, msg, change} = Actions.attack(w, "Vex", "goblin", "shortbow", &roller/1)
    {:ok, after_w} = change.(w)
    assert qty(after_w.characters["Vex"], "arrows") == 19
    assert msg =~ "Quedan 19 de flechas"
  end

  test "sin munición no se dispara; unas «Flechas» concedidas en castellano sirven" do
    empty = %{
      Archetypes.rogue()
      | inventory: Enum.reject(Archetypes.rogue().inventory, &(&1.name == "arrows"))
    }

    w = world(empty)
    assert {:error, msg} = Actions.attack(w, "Vex", "goblin", "shortbow", &roller/1)
    assert msg =~ "no tiene flechas"

    regranted = %{
      empty
      | inventory: empty.inventory ++ [%Item{name: "Flechas", qty: 1, kind: :gear}]
    }

    w = world(regranted)
    {:ok, _msg, change} = Actions.attack(w, "Vex", "goblin", "shortbow", &roller/1)
    {:ok, after_w} = change.(w)
    refute Enum.any?(after_w.characters["Vex"].inventory, &(&1.name == "Flechas"))
  end

  test "una daga lanzada sale de la pila del inventario" do
    w = world(Archetypes.rogue())

    {:ok, msg, change} =
      Actions.attack(w, "Vex", "goblin", "dagger", &roller/1, "normal", nil, 20)

    {:ok, after_w} = change.(w)
    assert qty(after_w.characters["Vex"], "dagger") == 1
    assert msg =~ "queda junto al blanco"
  end

  test "un monstruo arquero no lleva inventario y dispara igual" do
    w = world(Archetypes.rogue())

    assert Dragonex.Rules.Consumables.check(
             Monsters.goblin(),
             Dragonex.Heroes.Equipment.weapon("shortbow"),
             false
           ) == :ok

    assert w.characters["goblin"]
  end

  test "Ataque extra y Oleada no fabrican flechas y revalidan el inventario antes de aplicar" do
    archer = %{
      Archetypes.rogue()
      | level: 5,
        class: "fighter",
        inventory: [
          %Item{name: "Flechas", qty: 1, kind: :ammo}
        ]
    }

    w = world(archer)

    for action <- [&Actions.attack/5, &Actions.action_surge/5] do
      {:ok, _, change} = action.(w, "Vex", "goblin", "shortbow", &miss/1)
      {:ok, paid} = change.(w)
      assert paid.characters["Vex"].inventory == []
      assert_received :swing
      refute_received :swing
      assert {:error, _} = change.(put_in(w.characters["Vex"].inventory, []))
    end
  end

  test "el equipo inicial en plural y la jabalina recuperada se gastan por lanzamiento" do
    fighter = %{
      Archetypes.fighter()
      | level: 5,
        inventory: [
          %Item{name: "javelins", qty: 1, kind: :gear}
        ]
    }

    w = world(fighter)
    {:ok, _, change} = Actions.attack(w, "Thane", "goblin", "javelin", &miss/1, :normal, nil, 20)
    {:ok, paid} = change.(w)
    assert_received :swing
    assert_received :swing
    refute_received :swing
    assert paid.characters["Thane"].inventory == []
    refute Actions.weapon_definition(paid, "Thane", "javelin")

    {:ok, recovered} = World.grant_item("Thane", "Jabalina", 1, false, loot: true).(paid)

    {:ok, _, again} =
      Actions.attack(recovered, "Thane", "goblin", "javelin", &miss/1, :normal, nil, 20)

    {:ok, spent} = again.(recovered)
    assert_received :swing
    refute_received :swing
    refute Actions.weapon_definition(spent, "Thane", "javelin")
  end

  test "un dardo del equipo de monje se consume también sin distancia explícita" do
    monk = %{
      Archetypes.rogue()
      | class: "monk",
        inventory: [%Item{name: "darts", qty: 10, kind: :gear}]
    }

    w = world(monk)
    {:ok, _, change} = Actions.attack(w, "Vex", "goblin", "dardo", &miss/1)
    {:ok, paid} = change.(w)
    assert qty(paid.characters["Vex"], "darts") == 9
  end

  defp miss(20) do
    send(self(), :swing)
    2
  end
end
