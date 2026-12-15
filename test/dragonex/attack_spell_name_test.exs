defmodule Dragonex.AttackSpellNameTest do
  use ExUnit.Case, async: true

  alias Dragonex.{Actions, Archetypes, Monsters, World}

  test "make_attack with a known spell's name points to cast_spell instead of listing weapons" do
    w =
      World.new(
        characters: %{"Lyra" => Archetypes.wizard(), "Goblin" => Monsters.goblin(name: "Goblin")}
      )

    assert {:error, message} = Actions.attack(w, "Lyra", "Goblin", "firebolt", fn _ -> 10 end)
    assert message =~ "es un conjuro de Lyra" and message =~ "cast_spell"

    assert {:error, message} = Actions.attack(w, "Lyra", "Goblin", "longbow", fn _ -> 10 end)
    assert message =~ "Armas disponibles"
  end
end
