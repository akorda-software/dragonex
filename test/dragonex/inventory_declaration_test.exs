defmodule Dragonex.InventoryDeclarationTest do
  use ExUnit.Case, async: true

  alias Dragonex.InventoryDeclaration, as: Decl

  describe "castellano" do
    test "recogidas reales de playtests" do
      for text <- [
            "—Ahí está… —Cojo el libro con cuidado, pasando el pulgar por la cubierta gastada—.",
            "Entro en el almacén y recojo la campanilla de cobre de Berta.",
            "Subo al altillo, abro el arcón azul y tomo el libro de cuentas.",
            "Me guardo la llave en el cinturón.",
            "Meto el farol en mi mochila.",
            "Lo cojo y lo examino."
          ] do
        assert Decl.kind(text) == :pickup, text
      end
    end

    test "entregas, también en voz citada" do
      for text <- [
            "Bajo y le entrego el libro a Mira.",
            "Se lo doy a Berta sin decir nada.",
            "Le devuelvo la campanilla.",
            "—Aquí tienes tu dichoso libro. Espero que valga lo que ha costado.",
            "«Toma, es tuyo», le digo a Mira.",
            "Dejo el botón de latón sobre el pretil de piedra junto a mí."
          ] do
        assert Decl.kind(text) == :delivery, text
      end
    end

    test "recoger y entregar en la misma declaración" do
      assert Decl.kind("Cojo el libro, bajo y se lo doy a Mira.") == :both
    end

    test "gestos y armas no cuentan" do
      for text <- [
            "¡Malditas ratas! Avanzo hacia la que queda y le doy un tajo con la espada.",
            "Le doy las gracias a Mira y salgo.",
            "Tomo aire y subo la escalera.",
            "Desenvaino la espada y me coloco en la entrada.",
            "Asiento, guardo la espada y me vuelvo hacia Lyra y Vex.",
            "Levanto la vista hacia el altillo.",
            "Doy un paso atrás y guardo silencio.",
            "Me doy cuenta de que la escalera cruje.",
            "Miro a Mira y le pregunto dónde está el arcón.",
            # Falsos positivos reales de playtests (2026-10-12).
            "Me siento en un saco de harina y le pregunto a Mira qué hará ahora.",
            "—Tranquila —digo, limpiando la hoja en un saco de harina antes de envainarla—.",
            "Subo con cuidado, y si ese peldaño está podrido, le doy un buen pisotón.",
            "Le doy una palmada al hombro bueno y guardo el cuchillo.",
            "Saco el cuchillo de caza con la mano izquierda y ataco a la rata.",
            "Levanto la jarra de estaño en un brindis hacia la tabernera.",
            "Examino los arbustos. Solo observo este tramo: no avanzo ni recojo nada.",
            "Yo me quedo con mi guiso y escucho vuestras ideas.",
            "Dejo que el calor de la taberna me reciba.",
            # Ronda 2 de auditoría (2026-12-11): sacar el foco propio.
            "Mientras tanto, saco la varita y la mantengo lista.",
            "Saco mi símbolo sagrado y rezo en voz baja.",
            "Guardo el mapa y sigo a Mira."
          ] do
        assert Decl.kind(text) == nil, text
      end
    end
  end

  describe "inglés" do
    test "recogidas y entregas" do
      assert Decl.kind("I climb up and take the ledger from the chest.", :en) == :pickup
      assert Decl.kind("I pick it up and put it in my pack.", :en) == :pickup
      assert Decl.kind("I hand the ledger to Mira.", :en) == :delivery
      assert Decl.kind("\"Here's your ledger,\" I tell her.", :en) == :delivery
      assert Decl.kind("I grab the bell and give it to Berta.", :en) == :both
      assert Decl.kind("I keep the silver key.", :en) == :pickup
      assert Decl.kind("I keep the map.", :en) == :pickup
    end

    test "gestos y armas no cuentan" do
      for text <- [
            "I take a deep breath and climb the ladder.",
            "I draw my sword and charge the rat.",
            "I take out my wand and keep it ready.",
            "I pull out the map and check the road.",
            "I give her a nod and leave.",
            "I take cover behind the sacks.",
            "I look around the loft.",
            "\"Show yourself slowly, and keep your hands where I can see them.\"",
            "Keep back, Vex, and keep calm.",
            "\"Good, keep those hands open. Now tell me the name.\"",
            "Borin, keep the door barred behind us. Lyra, Vex, with me.",
            # r6 tower/crypt: both paused the DM as false pickups.
            "I take a torch from my pack and light it, then step onto the stair.",
            "Then I'll take a closer look at the bell, carefully, without ringing it.",
            "I keep my shield between her and the stairwell while I wait for her answer.",
            "\"Aldric, we're not here to take the book. Tell us what's unfinished.\"",
            "I keep the pen poised over the line. \"I'll put it down exactly as you give it.\"",
            "Vex, keep watching that stair. Lyra keeps her torch raised toward the stairwell.",
            "Thane, keep the stairs and the corridor covered while I keep an arrow ready.",
            "If it isn't you, tell me how to keep it below us. We can take it by surprise.",
            "Keep the torch on that seam and the light from reaching the shutter.",
            "Keep that chain in your sights. Vex, take the shot when it moves.",
            "You take the closer one and try to get behind it.",
            "I take hold of the ladder and climb toward the loft.",
            "I take my place in the gap along the timber wall. Take your time, Sergeant.",
            "Let it pass the stones and take it quietly. I'll take the front.",
            "I grab the rail and call down to Captain Joren.",
            "She pulls a note from her pocket, then turns to Thane with a nod.",
            "Lyra kneels beside Thane, pressing a hand over his wound.",
            "If there's something he'd want you to keep, I'd rather you have it.",
            "I'll keep to the far side of the path. Vex, keep watch on that crack.",
            "I keep my spear braced on the timber rail. Keep that bearing marked.",
            "I'll take a rider and two spears to scout that gully.",
            "Before I hand it over, is this the book you were after?",
            "Kael, take point with Aldric behind you. Thane, take it while I get to cover."
          ] do
        assert Decl.kind(text, :en) == nil, text
      end

      assert Decl.kind("Saco una antorcha de mi mochila y la enciendo.") == nil
      assert Decl.kind("Me llevo la mano al hombro herido y aprieto los dientes.") == nil
      assert Decl.kind("Saco mi pequeño espejo de bolsillo y lo deslizo por la rendija.") == nil
      assert Decl.kind("Saco el botiquín y te aprieto una venda limpia.") == nil
    end

    test "sacar algo del propio equipo no tapa una recogida real" do
      assert Decl.kind("I take the dagger from the goblin's belt.", :en) == :pickup

      assert Decl.kind("I take a torch from my pack and grab the key from the altar.", :en) ==
               :pickup

      assert Decl.kind("Saco una antorcha de mi mochila y cojo la llave del altar.") == :pickup
      assert Decl.kind("I won't leave it here: I take the book.", :en) == :pickup
      assert Decl.kind("I pick up the fallen pen from the floorboards.", :en) == :pickup
      assert Decl.kind("Keep the sketch and mark the bend by the oak.", :en) == :pickup
      assert Decl.kind("Guardo el medallón en mi bolsa.") == :pickup
      assert Decl.kind("I take a spear from the stack and hold the gap.", :en) == :pickup
      assert Decl.kind("I hand the lantern back to the sergeant.", :en) == :delivery
      assert Decl.kind("Me agarro a la raíz con la mano libre y me impulso hacia la roca.") == nil
      assert Decl.kind("Me agarro a la raíz y cojo el amuleto del barro.") == :pickup
    end
  end

  test "sin texto no hay intención" do
    assert Decl.kind(nil) == nil
    assert Decl.kind("") == nil
  end

  describe "préstamo temporal con devolución inmediata" do
    test "el caso 1010/63 exige los dos tramos aunque el saldo final sea cero" do
      text =
        "Ada, ¿me prestas el sello un instante para ver mejor la efigie? " <>
          "Cuando ella me lo presta, lo miro y se lo devuelvo inmediatamente a Ada. " <>
          "El encargo sigue terminado."

      assert Decl.kind(text) == :round_trip
      assert Decl.legacy_kind(text) == :delivery
    end

    test "recibir o prestar y devolver de inmediato, en ambos idiomas" do
      for text <- [
            "Tomo prestado el sello y lo devuelvo enseguida.",
            "Cojo el sello un instante y acto seguido se lo devuelvo a Ada.",
            "Le presto mi sello a Ada y ella me lo devuelve inmediatamente.",
            "Me prestas el sello un momento, lo examino y te lo devuelvo.",
            "Te presto mi trofeo un momento y me lo devuelves.",
            "Le pido prestado el sello a Ada, lo examino y se lo devuelvo inmediatamente."
          ] do
        assert Decl.kind(text) == :round_trip, text
      end

      for text <- [
            "Ada, can I borrow the seal for a moment? I examine it and immediately return it to Ada.",
            "I take the seal briefly and hand it back right away.",
            "I lend Ada my seal and get it back immediately.",
            "I borrow the seal for a moment, examine it and give it back.",
            "I lend you my trophy for a moment and you return it."
          ] do
        assert Decl.kind(text, :en) == :round_trip, text
      end
    end

    test "una petición, entrega ordinaria o devolución negada no implica ida y vuelta" do
      for {text, locale} <- [
            {"Ada, ¿me prestas el sello?", :es},
            {"Cojo el libro y se lo doy a Mira.", :es},
            {"Tomo prestado el sello, pero no se lo devuelvo inmediatamente.", :es},
            {"Le presto el sello, pero ella no me lo devuelve inmediatamente.", :es},
            {"Miro el sello sin tocarlo.", :es},
            {"Can I borrow the seal?", :en},
            {"I borrow the seal but do not return it immediately.", :en},
            {"I take the ledger and give it to Mira.", :en},
            {"Me prestas el sello un momento y te lo devuelvo mañana.", :es},
            {"Te presto mi trofeo un momento y me lo devuelves otro día.", :es},
            {"I borrow the seal briefly and return it tomorrow.", :en},
            {"I lend you my trophy for a moment and get it back later.", :en}
          ] do
        refute Decl.kind(text, locale) == :round_trip, text
      end
    end
  end

  test "legacy classification treats a returned loan as a delivery when resuming a paid beat" do
    assert Decl.legacy_kind("Cojo el libro.") == :pickup
    assert Decl.legacy_kind("Cojo el libro y se lo doy a Mira.") == :both

    assert Decl.legacy_kind("I borrow the seal briefly and return it immediately.", :en) ==
             :delivery

    assert Decl.legacy_kind("Solo miro el sello.") == nil
    assert Decl.legacy_kind(nil) == nil
  end
end
