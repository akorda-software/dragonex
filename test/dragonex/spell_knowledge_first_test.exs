defmodule Dragonex.SpellKnowledgeFirstTest do
  # r4 audit: a spell the caster does not know, aimed at something that is
  # not in the world, was refused for the target and the DM talked about
  # unregistered lights instead of the missing spell.
  use ExUnit.Case, async: true

  alias Dragonex.{Actions, Archetypes, World}

  defp world do
    c = Archetypes.wizard()
    World.new(characters: %{c.name => c}, phase: :exploration)
  end

  test "an unknown spell is reported before a missing target, with the known list" do
    w = world()
    caster = w.characters |> Map.keys() |> hd()

    assert {:error, msg} =
             Actions.spell(w, caster, "detect magic", "luces azuladas", fn _ -> 10 end)

    assert msg =~ "no conoce detect magic"
    assert msg =~ "Sus conjuros:"
    refute msg =~ "objetivo"
  end

  test "a known spell at a missing target still names the target" do
    w = world()
    caster = w.characters |> Map.keys() |> hd()
    known = hd(w.characters[caster].spells).name

    assert {:error, msg} = Actions.spell(w, caster, known, "luces azuladas", fn _ -> 10 end)
    assert msg =~ "no existe el objetivo: luces azuladas"
  end
end
