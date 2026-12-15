defmodule Dragonex.TextMetaR10Test do
  @moduledoc """
  r10 sanitizer: new interface meta from the six tables, companions' answers
  summarised as «Responde a X que…», and cuts that used to leave a broken
  fragment or an open quote (B #202).
  """

  use ExUnit.Case, async: true

  alias Dragonex.{I18n, Text}

  defp es(fun), do: I18n.with_locale(:es, fun)
  defp en(fun), do: I18n.with_locale(:en, fun)

  test "Spanish interface meta is dropped, the scene stays" do
    cases = [
      {"Lyra se inclina sobre el anillo. No se registra ningún cambio en el mundo: el anillo y las huellas quedan para que el DM los resuelva.",
       "Lyra se inclina sobre el anillo."},
      {"Las runas laten. Por ahora no hay tirada que resolver; la respuesta de las runas queda para el turno del DM.",
       "Las runas laten."},
      {"El combate ya está abierto y el orco de pieles aguarda entre la niebla.",
       "El orco de pieles aguarda entre la niebla."},
      {"Thane, el primero en actuar, tiene el paso libre hacia la criatura.",
       "Thane tiene el paso libre hacia la criatura."},
      {"La duda sigue abierta, y Vex responderá a tu pregunta desde la escalera. El goteo sigue.",
       "El goteo sigue."},
      {"Thane no puede atacar de nuevo en este turno, así que se queda en pie junto a su compañero.",
       "Thane se queda en pie junto a su compañero."}
    ]

    for {text, expected} <- cases do
      assert es(fn -> Text.scrub(text, "dm") end) == expected, text
    end
  end

  test "English interface meta is dropped" do
    cases = [
      {"The orc stands unhurt. Lyra has one first-level slot left.", "The orc stands unhurt."},
      {"Smoke drifts. Vex remains badly hurt, and the party must decide whether to press on.",
       "Smoke drifts."},
      {"Vex's account of the crossbow is already on record, and the circle waits. The steward nods.",
       "The steward nods."}
    ]

    for {text, expected} <- cases do
      assert en(fn -> Text.scrub(text, "dm") end) == expected, text
    end
  end

  test "a companion's answer loses the «Responde a X» envelope" do
    assert es(fn ->
             Text.scrub(
               "Responde a Vex: no vio hacia dónde huyó el encapuchado.",
               "Lyra",
               pc_names: ["Lyra", "Vex", "Thane"]
             )
           end) == "No vio hacia dónde huyó el encapuchado."

    assert es(fn ->
             Text.scrub("Responde a Vex que solo vio al encapuchado desde la maleza.", "Thane",
               pc_names: ["Lyra", "Vex", "Thane"]
             )
           end) == "Solo vio al encapuchado desde la maleza."

    assert en(fn ->
             Text.scrub(
               "Answers Thane from the edge of the hollow: from where she is, she cannot tell.",
               "Vex",
               pc_names: ["Lyra", "Vex", "Thane"]
             )
           end) == "From where she is, she cannot tell."
  end

  test "a PC's spoken words are not cut as solo execution (B #202)" do
    text =
      ~s(Keeps low behind the boulder. "Vex, I see you by the clay pots. Get a look at the fuses, then come back to me. If that orc turns his head toward the cart track, I'm going over the rocks to cover you.")

    out =
      en(fn ->
        Text.scrub(text, "Thane", pc_names: ["Lyra", "Vex", "Thane"], wait_for_human: true)
      end)

    assert out =~ "turns his head toward the cart track"
  end

  test "a cut that would end on a function word drops the clause instead" do
    out =
      en(fn ->
        Text.scrub("The gate creaks. Thane keeps watch over the walks toward the gate.", "Thane",
          pc_names: ["Lyra", "Vex", "Thane"],
          wait_for_human: true
        )
      end)

    assert out == "The gate creaks."
  end

  test "«le quedan» goes only before an HP figure (r11 F #286)" do
    kept = "Lyra no puede atenderla todavía, porque ya no le quedan casillas de conjuro."
    assert Dragonex.Text.scrub(kept) == kept
    refute Dragonex.Text.scrub("Al orco le quedan 7 pg y gruñe.") =~ "7"
  end

  describe "r11 meta and glued sentences" do
    test "Spanish engine meta goes, the fiction stays" do
      cases = [
        {"Según lo que describe el DM, la puerta está entreabierta.",
         "La puerta está entreabierta."},
        {"Thane sigue la fuga que describió el DM hasta la grieta.",
         "Thane sigue la fuga hasta la grieta."},
        {"Vex tensa el arco. Quedan 19 flechas en su carcaj.", "Vex tensa el arco."},
        {"La iniciativa abre con Vex. El orco ruge.", "El orco ruge."}
      ]

      for {text, expected} <- cases, do: assert(Dragonex.Text.scrub(text) == expected, text)
    end

    test "English engine meta goes and a dropped sentence never glues its neighbours" do
      Dragonex.I18n.put_locale(:en)
      on_exit(fn -> Dragonex.I18n.put_locale(:es) end)

      cases = [
        {"Joren nods to you. Wait until the DM says so. A horn sounds.",
         "Joren nods to you. A horn sounds."},
        {"Thane nods. Thane's action this turn has already been spent. The gate creaks.",
         "Thane nods. The gate creaks."},
        {"Her last first-level slot is now spent. She breathes.", "She breathes."},
        {"Lyra is first to act. The rats squeal.", "The rats squeal."},
        {"Mira smiles. The errand is done.", "Mira smiles."},
        {~s(She said, "Wait." Then she left.), ~s(She said, "Wait." Then she left.)}
      ]

      for {text, expected} <- cases, do: assert(Dragonex.Text.scrub(text, "dm") == expected, text)
    end
  end

  describe "r12 broken sentences and meta" do
    test "a stat-only clause goes whole and «le quedan» keeps a bare count" do
      en(fn ->
        assert Text.scrub(
                 "The bolt keeps its steady tone, and the dummy now stands at 18 of 20 HP.",
                 "dm"
               ) == "The bolt keeps its steady tone."

        assert Text.scrub(
                 "The dummy stands at 19 of 20 HP, and the steward notes the result on his slate.",
                 "dm"
               ) == "The steward notes the result on his slate."

        assert Text.scrub("The orc is at 4/15 HP and remains in the fight.", "dm") ==
                 "The orc remains in the fight."
      end)

      es(fn ->
        assert Text.scrub("Vex ha gastado una flecha y le quedan 19.", "dm") ==
                 "Vex ha gastado una flecha y le quedan 19."

        assert Text.scrub("Thane resiste; le quedan 5 pg.", "dm") == "Thane resiste."
      end)
    end

    test "new receipt and bookkeeping phrases are dropped" do
      en(fn ->
        cases = [
          {"Lyra's missile felled the orc, leaving her with no first-level slots, while Joren waits.",
           "Lyra's missile felled the orc, while Joren waits."},
          {"Thane already carries the ledger, so nothing changes in his pack. Mira smiles.",
           "Mira smiles."},
          {"The square is quiet. The errand to recover the ledger stays closed.",
           "The square is quiet."},
          {"The dummy is still at full health. The steward nods.", "The steward nods."},
          {"The dummies have not been registered yet. Begin.", "Begin."},
          {"Lyra's remaining first-level slot is now her only one. She steadies.",
           "She steadies."}
        ]

        for {text, expected} <- cases, do: assert(Text.scrub(text, "dm") == expected, text)
      end)

      es(fn ->
        cases = [
          {"Según la última descripción del hueco, la piedra está fría.", "La piedra está fría."},
          {"Vex deja el cordel a la vista. Lo que haya encontrado queda por revelar.",
           "Vex deja el cordel a la vista."},
          {"La hoja queda junto al cuerpo, y Vex aún no la ha recogido.",
           "La hoja queda junto al cuerpo."},
          {"Lyra, el turno sigue en tus manos. El viento sopla.", "El viento sopla."}
        ]

        for {text, expected} <- cases, do: assert(Text.scrub(text, "dm") == expected, text)
      end)
    end
  end

  describe "r13 over-pruning and meta" do
    test "the combat opening keeps the creatures when it says the fight begins (D #17)" do
      en(fn ->
        assert Text.scrub(
                 "Two giant rats burst out from between the flour sacks, their eyes glinting in the dim mill as the fight begins. Lyra acts first, and the rest of the party braces for the swarm.",
                 "dm"
               ) ==
                 "Two giant rats burst out from between the flour sacks, their eyes glinting in the dim mill."
      end)

      es(fn ->
        assert Text.scrub(
                 "Dos ratas gigantes salen de entre los sacos mientras el combate comienza. Lyra actúa primero.",
                 "dm"
               ) == "Dos ratas gigantes salen de entre los sacos."
      end)
    end

    test "new receipt and bookkeeping phrases are dropped" do
      en(fn ->
        cases = [
          {"Vex kneels by the chest. What she noticed is there for the DM to reveal.",
           "Vex kneels by the chest."},
          {"Vex's declaration to wait by the door is noted. The wind rises.", "The wind rises."},
          {"The ledger stays on the table; it has not yet changed hands. Mira nods.",
           "Mira nods."},
          {"Mira's errand is complete. The brook runs on.", "The brook runs on."},
          {"The steward's answer stands. No new effects were applied this beat.",
           "The steward's answer stands."},
          {"The barrels are scenery and not targets. The crowd murmurs.", "The crowd murmurs."},
          {"There is no combat sheet in the arena's records. The steward waits.",
           "The steward waits."},
          {"Thane nocks again, with 19 arrows left in his quiver. The orc snarls.",
           "The orc snarls."}
        ]

        for {text, expected} <- cases, do: assert(Text.scrub(text, "Lyra") == expected, text)
      end)

      es(fn ->
        cases = [
          {"Vex se agacha junto al cofre y aguarda la respuesta del DM.", ""},
          {"Lyra baja la vara. Lo que haya descubierto queda en manos del DM.", "Baja la vara."},
          {"La escalera cruje. Te toca decidir.", "La escalera cruje."},
          {"El viento sopla. Es el turno de Lyra.", "El viento sopla."},
          {"Thane tensa el arco; le quedan diecinueve flechas.", ""},
          {"La puerta se abre. Queda por ver qué hay detrás.", "La puerta se abre."},
          {"La pregunta de Vex sigue pendiente. La niebla baja.", "La niebla baja."}
        ]

        for {text, expected} <- cases, do: assert(Text.scrub(text, "Lyra") == expected, text)
      end)
    end
  end

  describe "r14 over-pruning and meta" do
    test "death-save tallies and bookkeeping are dropped (B-4, D-2, E-4)" do
      en(fn ->
        cases = [
          {"Thane's breath rattles; one failure marked, two more to go. The wind howls.",
           "The wind howls."},
          {"Vex's death save succeeds with a roll of 12, marking one success. Rain falls.",
           "Rain falls."},
          {"So he now has two successes and two failures. The orc turns.", "The orc turns."},
          {"Vex has already won three death saves, so no roll is needed. The gate creaks.",
           "The gate creaks."},
          {"The errand for Mira's ledger is complete. The millrace hums.", "The millrace hums."},
          {"The straw dummy is now a registered practice target. Sand drifts.", "Sand drifts."}
        ]

        for {text, expected} <- cases, do: assert(Text.scrub(text, "dm") == expected, text)
      end)

      es(fn ->
        assert Text.scrub(
                 "Su análisis le da una lectura clara, y espera a que el grupo decida el siguiente paso. El goteo sigue.",
                 "Lyra"
               ) == "El goteo sigue."
      end)
    end

    test "a cut recovery figure keeps a whole sentence (B-6)" do
      en(fn ->
        out = Text.scrub("Thane is stable and will regain 1 HP in about an hour.", "dm")
        assert out =~ "regain consciousness in about an hour"
      end)
    end

    test "the combat clause with a place goes, the creatures stay (C-7)" do
      es(fn ->
        assert Text.scrub(
                 "Dos esqueletos se alzan de los nichos mientras el combate comienza en la galería.",
                 "dm"
               ) == "Dos esqueletos se alzan de los nichos."
      end)
    end

    test "a companion's own «Susurra:» line stays (C-4)" do
      es(fn ->
        text = "Susurra: «Ese sollozo se ha cortado de golpe; algo lo ha oído.»"
        assert Text.scrub(text, "Vex", pc_names: ["Vex", "Thane", "Lyra"]) == text
      end)
    end

    test "a subordinate whose verb was cut goes with it (D-6)" do
      en(fn ->
        out =
          Text.scrub(
            "Lyra tucks the ledger under her arm, as the party walks toward the village, as Thane asked.",
            "Lyra",
            pc_names: ["Lyra", "Thane", "Vex"],
            wait_for_human: true
          )

        refute out =~ "as the party"
        assert out =~ "ledger"
      end)
    end
  end

  describe "r15 meta and over-pruning" do
    test "Spanish death-save verdicts, spent actions and openings are dropped" do
      es(fn ->
        cases = [
          {"Su primera salvación de muerte ha fallado. El frío sube por las losas.",
           "El frío sube por las losas."},
          {"Vex aprieta los dientes; su primera salvación de muerte es un éxito. La cera gotea.",
           "La cera gotea."},
          {"Su chequeo de Percepción sale bien. El viento cambia.", "El viento cambia."},
          {"La lucha ya ha empezado, y el primer movimiento es de Vex. El hueso cruje.",
           "El hueso cruje."},
          {"La acción de Vex ya está gastada. El esqueleto gira.", "El esqueleto gira."},
          {"Vex ya no actúa. La antorcha chisporrotea.", "La antorcha chisporrotea."}
        ]

        for {text, expected} <- cases, do: assert(Text.scrub(text, "dm") == expected, text)
      end)
    end

    test "English tallies and engine receipts are dropped, a siege engine stays" do
      en(fn ->
        cases = [
          {"I'm down to seven of twelve, but I can hold. The drums roll.", "The drums roll."},
          {"Thane waits for the group to decide what comes next. Rain hisses.", "Rain hisses."},
          {"The target is not yet in the engine's records. Sand drifts.", "Sand drifts."},
          {"The dummies stay registered for practice. The steward nods.", "The steward nods."},
          {"The orc's greataxe is now in Vex's possession. Smoke rises.", "Smoke rises."},
          {"Vex no longer carries it until it is picked up. The gate groans.",
           "The gate groans."},
          {"Vex's failed stealth means the sentry turns. Torches flare.", "Torches flare."}
        ]

        for {text, expected} <- cases, do: assert(Text.scrub(text, "dm") == expected, text)

        siege = "The siege engine creaks closer to the gate."
        assert Text.scrub(siege, "dm") == siege
      end)
    end

    test "a combat opening in the main clause keeps what follows (A #110)" do
      es(fn ->
        assert Text.scrub(
                 "El combate ha comenzado en la escalera de caracol, y la figura se mantiene a pocos pasos.",
                 "dm"
               ) == "La figura se mantiene a pocos pasos."
      end)
    end

    test "the PC's own «y susurra:» line stays (C #25)" do
      es(fn ->
        text =
          "Escudriña la oscuridad de donde llega el roce de huesos y susurra: «Lyra, mantén el sello a la vista.»"

        assert Text.scrub(text, "Thane", pc_names: ["Thane", "Lyra", "Vex"]) == text

        npc = "El tabernero se inclina y susurra: «No bajéis.»"
        refute Text.scrub(npc, "Thane", pc_names: ["Thane", "Lyra", "Vex"]) =~ "No bajéis"
      end)
    end

    test "«leaving it» keeps an object when its figure goes (E #19)" do
      en(fn ->
        out =
          Text.scrub("The bolt scorches the burlap, leaving it at 14 of 20 HP.", "dm")

        assert out =~ "leaving it battered"
      end)
    end
  end

  describe "r16 meta" do
    test "Spanish verdicts, receipts and hand-offs (C #86, A #114, F #234, F #189, C #382, F #63, A #92)" do
      es(fn ->
        cases = [
          {"Lyra se aferra a la vida entre el frío: ha superado su primera salvación contra la muerte. Desde el fondo, el eco de pasos sigue.",
           "Desde el fondo, el eco de pasos sigue."},
          {"Da un paso atrás. Con su chequeo de Arcano superado, sigue los trazos con la mirada.",
           "Da un paso atrás. Sigue los trazos con la mirada."},
          {"Avanza sin hacer ruido hasta Vex. Su sigilo resulta eficaz y se coloca a su lado.",
           "Avanza sin hacer ruido hasta Vex."},
          {"Lyra ya tiene el bastón listo para cubrir a Vex, y lo que hagan a continuación queda en sus manos.",
           "Lyra ya tiene el bastón listo para cubrir a Vex."},
          {"Lyra inspecciona los huesos. Thane responderá por sí mismo sobre si el aldeano puede caminar.",
           "Lyra inspecciona los huesos."},
          {"La bestia no retrocede: sus ojos siguen fijos en el zarzal, y el combate continúa.",
           "La bestia no retrocede: sus ojos siguen fijos en el zarzal."},
          {"Se pega al muro. Se mantiene atento a la escalera y espera a que Thane decida.",
           "Se pega al muro."}
        ]

        for {text, expected} <- cases, do: assert(Text.scrub(text, "dm") == expected, text)

        speech =
          ~s(Lyra hace una tirada de salvación contra la muerte, mientras susurra: "Vex... el de la entrada dispara.")

        assert Text.scrub(speech, "dm") =~ "el de la entrada dispara"
      end)
    end

    test "English verdicts, slots, errands and waits (D #282, E #103, E #43, D #271, D #285, D #217, E #61, E #12, B #22)" do
      en(fn ->
        cases = [
          {"Studies the ledger's margins for a hidden mark, but her arcana check fails and she finds nothing she can be sure of.",
           "Studies the ledger's margins for a hidden mark, she finds nothing she can be sure of."},
          {"Lyra's study of the circle succeeds: she reads the rhythm of its pulse.",
           "She reads the rhythm of its pulse."},
          {"Vex's careful search of the barrels succeeds, and she keeps her eyes on the field.",
           "She keeps her eyes on the field."},
          {"The beast collapses at the rim of the circle, and Lyra's slot for the spell is spent.",
           "The beast collapses at the rim of the circle."},
          {"Mira keeps the ledger on her table, and the errand stands delivered.",
           "Mira keeps the ledger on her table."},
          {"The reckonings show no sign of anyone asking, so the errand ends here with the ledger back in her hands.",
           "The reckonings show no sign of anyone asking."},
          {"Thane finds nothing hidden. His question to Mira about a second copy waits for her answer.",
           "Thane finds nothing hidden."},
          {"Nothing turns up. The steward's request for the slate is still waiting on the steward's answer.",
           "Nothing turns up."},
          {"The circle keeps its glow. No roll or creature has been summoned yet; the circle stays quiet.",
           "The circle keeps its glow."},
          {"She stays out of the workers' way and waits to see whether the group wants her to look closer.",
           "She stays out of the workers' way."}
        ]

        for {text, expected} <- cases, do: assert(Text.scrub(text, "Lyra") == expected, text)

        kept = "The goblin's roll of the barrel sends it crashing down the slope."
        assert Text.scrub(kept, "dm") == kept
      end)
    end
  end
end
