defmodule Dragonex.RangedInMeleeTest do
  @moduledoc """
  Un ataque a distancia con un enemigo consciente trabado cuerpo a cuerpo
  (intercambio de este asalto o del anterior) va con desventaja; el cuerpo a
  cuerpo, los conjuros de toque y un enemigo inconsciente no la imponen.
  """
  use ExUnit.Case, async: true

  alias Dragonex.{Actions, Archetypes, Character, Weapon, World}

  defp seq(values) do
    Process.put(:seq, values)

    fn _sides ->
      [h | rest] = Process.get(:seq)
      Process.put(:seq, rest)
      h
    end
  end

  defp shortbow do
    %Weapon{
      name: "shortbow",
      dice: "1d6",
      damage_type: "piercing",
      attack_ability: :dex,
      ranged: true
    }
  end

  defp dagger do
    %Weapon{
      name: "dagger",
      dice: "1d4",
      damage_type: "piercing",
      attack_ability: :dex,
      finesse: true
    }
  end

  defp goblin(name, hp \\ 30) do
    Character.new(name: name, class: "monster", hp: hp, max_hp: hp, ac: 12, side: "enemy")
  end

  defp world(extra \\ []) do
    vex = %{Archetypes.rogue(name: "Vex") | weapons: [shortbow(), dagger()]}

    w =
      Enum.reduce([vex, goblin("goblin") | extra], World.new(), fn c, w ->
        {:ok, w} = World.add_character(c).(w)
        w
      end)

    {:ok, w} = World.begin_combat(["Vex", "goblin" | Enum.map(extra, & &1.name)]).(w)
    w
  end

  defp engaged(w, foe), do: World.record_melee_contact(w, "Vex", foe)

  # d20s 18 then 2: a hit at normal, a miss with disadvantage.
  defp shoot(w, weapon \\ "shortbow"),
    do: Actions.attack(w, "Vex", "goblin", weapon, seq([18, 2, 3, 3, 3, 3]))

  defp hit?({:ok, msg, _}), do: not (msg =~ ~r/fallo|falla|miss/i)

  test "sin trabarse, el arco tira normal" do
    assert hit?(shoot(world()))
  end

  test "trabado con el objetivo, el arco tira con desventaja" do
    refute hit?(shoot(world() |> engaged("goblin")))
  end

  test "trabado con otro enemigo distinto también impone desventaja" do
    w = world([goblin("orco")]) |> engaged("orco")
    refute hit?(shoot(w))
  end

  test "la daga cuerpo a cuerpo no sufre la desventaja" do
    assert hit?(shoot(world() |> engaged("goblin"), "dagger"))
  end

  test "un enemigo inconsciente ya no amenaza" do
    w = world([goblin("orco", 0)]) |> engaged("orco")
    assert hit?(shoot(w))
  end

  test "el arma se encuentra también con la etiqueta del brief «arco corto (shortbow)»" do
    assert hit?(shoot(world(), "arco corto (shortbow)"))
  end

  test "el intercambio de hace dos asaltos ya no cuenta" do
    w = world() |> engaged("goblin")
    {:ok, w} = World.next_round().(w)
    {:ok, w} = World.next_round().(w)
    assert hit?(shoot(w))
  end
end
