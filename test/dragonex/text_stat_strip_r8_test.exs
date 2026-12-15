defmodule Dragonex.TextStatStripR8Test do
  @moduledoc """
  Regresiones del saneador de cifras halladas en la auditoría r8: la limpieza
  de restos solo actúa junto a una cifra borrada de verdad, y los PG en
  singular, «N de sus M pg», «of M HP» y «for N fire damage» se quitan.
  """
  use ExUnit.Case, async: true

  alias Dragonex.I18n
  alias Dragonex.Text

  defp en(fun), do: I18n.with_locale(:en, fun)

  test "sin cifra borrada, «por completo», «tiene» y «con» al final de frase se conservan" do
    assert Text.scrub("Solo queda el campo mágico que la sella por completo.", "dm") ==
             "Solo queda el campo mágico que la sella por completo."

    assert Text.scrub("Es lo único que tiene.", "dm") == "Es lo único que tiene."
    assert Text.scrub("Ya sabes con quién.", "dm") == "Ya sabes con quién."
  end

  test "el resto colgante se quita cuando sí había una cifra" do
    out = Text.scrub("El goblin queda con **4 pg**. Gruñe.", "dm")
    refute out =~ "4"
    refute out =~ "queda con"
    assert out =~ "Gruñe."
  end

  test "«N de sus M pg» no deja la cifra suelta" do
    out = Text.scrub("El golpe pasa rozando y el orco, con 14 de sus 15 pg, trastabilla.", "dm")
    refute out =~ ~r/\d/
    assert out =~ "trastabilla"
  end

  test "«1 punto de vida» y «un punto de vida» en singular" do
    for text <- [
          "Con 1 punto de vida no debes adelantarte.",
          "No subas al altillo con un punto de vida."
        ] do
      out = Text.scrub(text, "Thane")
      refute out =~ "punto de vida"
      refute out =~ ~r/\d/
    end
  end

  test "un monstruo en inglés: «at 4 of 13 HP» y «for 9 fire damage»" do
    en(fn ->
      out =
        Text.scrub(
          "Lyra's firebolt hits the skeleton for 9 fire damage, leaving it badly battered at 4 of 13 HP.",
          "dm"
        )

      refute out =~ ~r/\d/
      refute out =~ "damage"
      assert out =~ "badly battered"
    end)
  end

  test "en inglés, «has» y «with» al final de frase se conservan" do
    en(fn ->
      assert Text.scrub("That is all she has.", "dm") == "That is all she has."

      assert Text.scrub("Nobody knows who he came with.", "dm") ==
               "Nobody knows who he came with."
    end)
  end

  test "«por 9 de daño de fuego» desaparece sin dejar la preposición" do
    out = Text.scrub("La saeta le acierta por 9 de daño de fuego, y el esqueleto cruje.", "dm")
    refute out =~ ~r/\d/
    refute out =~ "daño"
    assert out =~ "le acierta, y el esqueleto cruje."
  end

  test "r10: a clause that only reports PCs' HP goes whole, and «now at N» leaves no stub" do
    pcs = [pc_names: ["Lyra", "Vex", "Thane"]]

    assert Text.scrub(
             "Vex sigue a 2 pg y Lyra a 4, así que el grupo no está para pelear.",
             "dm",
             pcs
           ) ==
             "El grupo no está para pelear."

    assert Text.scrub("Lyra se encoge de dolor, ahora a 3 pg.", "dm", pcs) ==
             "Lyra se encoge de dolor."

    en(fn ->
      assert Text.scrub(
               "Vex is still at 2 HP and Lyra at 4, so the party is in no shape to fight.",
               "dm",
               pcs
             ) == "The party is in no shape to fight."

      assert Text.scrub("Lyra winces with a hiss of pain, now at 3 hit points.", "dm", pcs) ==
               "Lyra winces with a hiss of pain."
    end)
  end

  test "r10 E-4: a PC asking an NPC keeps the question; an inverted attribution is still the NPC's" do
    en(fn ->
      text =
        ~s(Then, keeping her voice low, she asks the steward, "Does this circle ever call the same creature twice?")

      assert Text.scrub(text, "Vex", pc_names: ["Lyra", "Vex", "Thane"]) == text
    end)
  end
end
