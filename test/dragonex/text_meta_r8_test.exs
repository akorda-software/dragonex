defmodule Dragonex.TextMetaR8Test do
  @moduledoc "Fugas de meta de la auditoría r8: recibos de herramientas e iniciativa."
  use ExUnit.Case, async: true

  alias Dragonex.I18n
  alias Dragonex.Text

  defp en(fun), do: I18n.with_locale(:en, fun)

  test "es: iniciativa y recibos narrados se quitan, la ficción queda" do
    out =
      Text.scrub("Vex, que ha ganado la iniciativa, es quien decide primero. El orco ruge.", "dm")

    assert out == "El orco ruge."

    out = Text.scrub("Su testimonio queda registrado. Aldric baja la vista.", "dm")
    assert out == "Aldric baja la vista."

    out = Text.scrub("Todavía no se ha entregado nada. Thane espera.", "dm")
    assert out == "Thane espera."

    out = Text.scrub("Su última casilla de conjuro está gastada. Lyra jadea.", "dm")
    assert out == "Lyra jadea."
  end

  test "en: initiative and receipts are dropped, the fiction stays" do
    en(fn ->
      assert Text.scrub("Initiative is set, and the clash begins. The orc roars.", "dm") ==
               "The orc roars."

      assert Text.scrub("Aldric's account is recorded. He looks away.", "dm") ==
               "He looks away."

      assert Text.scrub("Nothing has been handed over yet. Thane waits.", "dm") ==
               "Thane waits."

      assert Text.scrub("Her last spell slot is spent. Lyra gasps.", "dm") == "Lyra gasps."

      assert Text.scrub("Her Medicine check holds. The bleeding stops.", "dm") ==
               "The bleeding stops."
    end)
  end

  test "r9 variants: ambush/fight bookkeeping, first move, reply language" do
    assert Text.scrub("Los goblins saltan. La emboscada ha comenzado.", "dm") ==
             "Los goblins saltan."

    assert Text.scrub("Responde a Vex en castellano: según Vex, la marca es vieja.", "Lyra") ==
             "Según Vex, la marca es vieja."

    en(fn ->
      assert Text.scrub("The archer ducks behind his barrel. Vex has the first move.", "dm") ==
               "The archer ducks behind his barrel."

      assert Text.scrub("Its scimitar clatters across the stone. The fight is over.", "dm") ==
               "Its scimitar clatters across the stone."
    end)
  end

  test "a PC citing another PC is not an NPC world leak (r9 F #221)" do
    text =
      "—Según lo que dice Vex, la marca se parece al collar. Lo que sí reconozco es una marca de cautiverio."

    assert Text.scrub(text, "Lyra", pc_names: ["Lyra", "Vex", "Thane"]) == text
  end

  test "a companion may tell that a PC stops bleeding, not make it leave things (r9 C #159)" do
    opts = [pc_names: ["Lyra", "Vex", "Thane"]]

    assert Text.scrub("Lyra deja de sangrar y su respiración se estabiliza.", "Thane", opts) ==
             "Lyra deja de sangrar y su respiración se estabiliza."

    assert Text.scrub("Lyra deja la antorcha en el suelo.", "Thane", opts) == ""
  end
end
