defmodule Dragonex.TextActionMetaTest do
  use ExUnit.Case, async: true

  alias Dragonex.{I18n, Text}

  test "Spanish action-economy and engine/DM authority sentences are dropped" do
    for meta <- [
          "Lyra ya había gastado su acción en el conjuro.",
          "Su acción de este turno ya está gastada.",
          "El motor ha retenido el turno.",
          "Vex aguarda hasta que el DM diga qué ocurre."
        ] do
      assert Text.scrub("La niebla se espesa junto al pozo. " <> meta) ==
               "La niebla se espesa junto al pozo."
    end

    # Fiction that merely shares words survives.
    assert Text.scrub("El molinero gastó su última moneda en vino.") ==
             "El molinero gastó su última moneda en vino."
  end

  test "English action-economy and engine/DM authority sentences are dropped" do
    I18n.with_locale(:en, fn ->
      for meta <- [
            "Her action for this turn is spent.",
            "The engine has held the turn.",
            "Vex waits until the DM says what happens."
          ] do
        assert Text.scrub("Fog thickens by the well. " <> meta) == "Fog thickens by the well."
      end

      assert Text.scrub("The miller spent his last coin on wine.") ==
               "The miller spent his last coin on wine."
    end)
  end

  # r4 audit: receipts and tool bookkeeping narrated back as fiction.
  test "Spanish receipts, registry talk and check verdicts are dropped" do
    for meta <- [
          "Vex ya ha usado su acción de este turno.",
          "Las luces azuladas aún no están registradas en la escena, por lo que no hay objetivo.",
          "El inventario de Lyra sigue sin cambios."
        ] do
      assert Text.scrub("La niebla se espesa junto al pozo. " <> meta) ==
               "La niebla se espesa junto al pozo."
    end

    assert Text.scrub("El chequeo de Arcano de Lyra tiene éxito: reconoce la runa de Thoth.") ==
             "Reconoce la runa de Thoth."

    assert Text.scrub("Thane respira hondo. El combate ha terminado.", "Lyra") ==
             "Thane respira hondo."

    for meta <- [
          "El motor no permite traer otro enemigo ahora.",
          "Es una criatura con ficha, así que no puedo moverla.",
          "La entrega queda pendiente de confirmar."
        ] do
      assert Text.scrub("La niebla se espesa junto al pozo. " <> meta) ==
               "La niebla se espesa junto al pozo."
    end

    for meta <- [
          "Turno de Vex cerrado; la decisión queda en manos de Lyra.",
          "El siguiente movimiento es de Thane."
        ] do
      assert Text.scrub("Thane respira hondo. " <> meta, "dm") == "Thane respira hondo."
    end

    assert Text.scrub("El chequeo de Percepción de Thane tiene éxito, y ve una sombra.") ==
             "Ve una sombra."

    assert Text.scrub("El motor del molino gira sin descanso.") ==
             "El motor del molino gira sin descanso."

    assert Text.scrub("Vex ha usado la cuerda para bajar.") ==
             "Vex ha usado la cuerda para bajar."
  end

  test "English receipts, tool talk and check verdicts are dropped" do
    I18n.with_locale(:en, fn ->
      for meta <- [
            "Lyra's inventory is unchanged.",
            "Vex's pack and purse stay as they were.",
            "No tool was needed this beat; the scene waits on what she tells them next.",
            "The scene has been updated to show the iron chain.",
            "Vex has already used her action."
          ] do
        assert Text.scrub("Fog thickens by the well. " <> meta) == "Fog thickens by the well."
      end

      assert Text.scrub("Lyra's Arcana check succeeds: she recognises the rune.") ==
               "She recognises the rune."

      assert Text.scrub("Thieves' tools are not a toy, says Vex.") ==
               "Thieves' tools are not a toy, says Vex."

      assert Text.scrub("Vex, you have the first move in the fight.", "dm") == ""

      assert Text.scrub("Fog thickens by the well. The engine won't allow another enemy.") ==
               "Fog thickens by the well."

      assert Text.scrub("Fog thickens by the well. The handoff is pending confirmation.") ==
               "Fog thickens by the well."

      assert Text.scrub(
               "Thane exhales. Still waiting for Vex's answer on Vex's turn. The next move is Lyra's.",
               "dm"
             ) == "Thane exhales."

      assert Text.scrub("Thane's Perception check succeeds, and he spots a shadow.") ==
               "He spots a shadow."
    end)
  end
end
