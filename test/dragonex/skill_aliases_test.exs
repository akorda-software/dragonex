defmodule Dragonex.SkillAliasesTest do
  use ExUnit.Case, async: true

  alias Dragonex.{Actions, Archetypes, World}
  alias Dragonex.Rules.Skills

  test "Spanish skill names map to the canonical keys, with or without accents" do
    assert Skills.normalize("Arcano") == "arcana"
    assert Skills.normalize("percepción") == "perception"
    assert Skills.normalize("Juego de manos") == "sleight_of_hand"
    assert Skills.normalize("Trato con animales") == "animal_handling"
    assert Skills.known?("investigacion")
    # English keys and abilities are untouched.
    assert Skills.normalize("Animal Handling") == "animal_handling"
    refute Skills.known?("int")
  end

  test "a Spanish skill check applies the sheet's proficiency" do
    lyra = Archetypes.wizard()
    w = World.new(characters: %{"Lyra" => lyra})
    assert {:ok, message, _} = Actions.check(w, "Lyra", "arcano", 10, false, fn _ -> 10 end)
    assert message =~ "Arcano" and message =~ "prof 2"
  end
end
