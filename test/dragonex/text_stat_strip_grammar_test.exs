defmodule Dragonex.TextStatStripGrammarTest do
  # Borrar una cifra de PG no debe dejar la preposición que la introducía
  # colgando ("is unconscious at and…", "Con mis, prefiero…").
  use ExUnit.Case, async: true

  alias Dragonex.{I18n, Text}

  @opts [pc_names: ~w(Vex Lyra Thane), character_names: ~w(Vex Lyra Thane)]

  defp en(text, actor \\ "dm"),
    do: I18n.with_locale(:en, fn -> Text.scrub(text, actor, @opts) end)

  defp es(text, actor \\ "dm"),
    do: I18n.with_locale(:es, fn -> Text.scrub(text, actor, @opts) end)

  test "inglés: se va la preposición junto a la cifra" do
    assert en("Vex is unconscious at 0 HP and needs aid.") == "Vex is unconscious and needs aid."
    assert en("The orc falls back to 3/15 HP.") == "The orc falls back."

    assert en("The orc is at 4/15 HP and remains in the fight.") ==
             "The orc remains in the fight."

    assert en("The goblin hits Thane for 5 hp of damage.") == "The goblin hits Thane."

    assert en("I hold on with only my last 2 hp, then I step back.", "Thane") ==
             "I hold on, then I step back."
  end

  test "castellano: preposición y posesivo se van con la cifra" do
    assert es("Con mis 4 pg, prefiero esperar.", "Vex") == "Prefiero esperar."
    assert es("El orco queda a 3 PG y retrocede.") == "El orco retrocede."
    assert es("El orco está a 4/15 PG y sigue en pie.") == "El orco sigue en pie."

    assert es("Thane, a sus 5 pg, retrocede. El orco resiste con solo 2 PG.") ==
             "Thane, retrocede. El orco resiste."

    assert es("El goblin le pega por 7 pg de daño.") == "El goblin le pega."
  end

  test "sin cifra de PG el texto no se toca" do
    assert es("Con mis amigos, prefiero esperar a la noche.", "Vex") ==
             "Con mis amigos, prefiero esperar a la noche."

    assert en("The orc falls back to the door.") == "The orc falls back to the door."
  end
end
