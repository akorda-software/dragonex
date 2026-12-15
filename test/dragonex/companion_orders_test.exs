defmodule Dragonex.CompanionOrdersTest do
  use ExUnit.Case, async: true

  alias Dragonex.{Archetypes, World}
  alias Dragonex.Game.CompanionOrders

  defp world do
    Enum.reduce(
      [Archetypes.fighter(), Archetypes.rogue(), Archetypes.wizard()],
      World.new(),
      fn c, w ->
        {:ok, w} = World.add_character(c).(w)
        w
      end
    )
  end

  defp state do
    %{
      participants: %{"Vex" => %{kind: :human}, "Thane" => %{kind: :ai}, "Lyra" => %{kind: :ai}},
      pc_agents: %{"Thane" => :agent, "Lyra" => :agent}
    }
  end

  defp action(actor, text), do: %{type: :action, actor: actor, payload: %{"text" => text}}
  defp turn(actor), do: %{type: :turn, actor: actor, payload: %{"kind" => "start"}}

  test "una orden con vocativo a un compañero queda pendiente hasta su turno" do
    events = [turn("Vex"), action("Vex", "Thane, ve a por Joren mientras vigilo."), turn("dm")]

    assert {"Thane", "Vex", "Thane, ve a por Joren mientras vigilo."} =
             CompanionOrders.pending_in(events, state(), world())

    assert CompanionOrders.pending_in(events ++ [turn("Thane")], state(), world()) == nil
  end

  test "en inglés también" do
    events = [action("Vex", "Lyra: hand me the rope."), turn("dm")]
    assert {"Lyra", "Vex", _} = CompanionOrders.pending_in(events, state(), world())
  end

  test "una pregunta, una mención o un PJ caído no son órdenes" do
    for text <- ["Thane, ¿vienes conmigo?", "Miro a Thane y espero.", "Sigo el rastro."] do
      assert CompanionOrders.pending_in([action("Vex", text), turn("dm")], state(), world()) ==
               nil
    end

    down = put_in(world().characters["Thane"].hp, 0)
    events = [action("Vex", "Thane, ve a por Joren."), turn("dm")]
    assert CompanionOrders.pending_in(events, state(), down) == nil
  end

  test "solo cuenta la última declaración humana" do
    events = [
      action("Vex", "Thane, ve a por Joren."),
      turn("dm"),
      action("Vex", "Busco huellas.")
    ]

    assert CompanionOrders.pending_in(events, state(), world()) == nil
  end

  test "órdenes entre comillas o dichas a un compañero también cuentan (r9)" do
    orders = [
      {"Me agacho junto a la puerta. —Thane, vigila el pasillo mientras la abro.",
       "Thane, vigila el pasillo mientras la abro."},
      {"Le digo a Thane: «sujeta la cuerda y no la sueltes».",
       "Thane: «sujeta la cuerda y no la sueltes»"},
      {~s(I turn to Thane: "keep watch on the stairs."), ~s(Thane: "keep watch on the stairs.")}
    ]

    for {text, said} <- orders do
      assert {"Thane", "Vex", ^said} =
               CompanionOrders.pending_in([action("Vex", text), turn("dm")], state(), world())
    end

    for text <- ["Le pregunto a Thane: «¿has visto algo?»", "Me giro. —Thane, ¿vienes?"] do
      assert CompanionOrders.pending_in([action("Vex", text), turn("dm")], state(), world()) ==
               nil
    end
  end

  describe "r10: vocatives inside a quote, several names, combat boundary" do
    test "every companion addressed after a sentence inside a quote gets the order" do
      names = ["Vex", "Thane", "Lyra"]

      cases = [
        {~s(Thane se acerca al hueco. "Silencio total... eso no me gusta nada. Vex, ven aquí a mi lado y cubre la escalera. Lyra, no toques el anillo todavía; examínalo con cuidado desde ahí."),
         ["Vex", "Lyra"]},
        {~s(Lyra turns to the steward. "Then we'll rest in the alcove. Vex, sit down and don't argue with me. Thane, keep an eye on the door while we settle in."),
         ["Vex", "Thane"]},
        {~s(Vex susurra: "Ese olor a sangre no es de lobo. Thane, Lyra, avanzad en fila detrás de mí."),
         ["Thane", "Lyra"]},
        {~s(Vex avanza. "Sigo el rastro hacia el norte. Lyra, Thane, id detrás de mí y mantened la voz baja."),
         ["Lyra", "Thane"]},
        {~s(Vex hisses: "Fire's lit! I'm going for the cord, and Lyra, if you've got a shot at that orc, take it now!"),
         ["Lyra"]},
        {~s(Lyra kneels. "Vex, let me see that. Thane, keep watch at the arena's edge while I work." Then she asks the steward, "Is that alcove safe?"),
         ["Vex", "Thane"]}
      ]

      for {text, expected} <- cases do
        assert CompanionOrders.addressed(text, names) == expected, text
      end
    end

    test "r11: a line aimed at companions with a verb, or a reported request, is an order" do
      names = ["Vex", "Thane", "Lyra"]

      cases = [
        {~s(Le digo a Lyra en voz baja: «Quédate detrás de mí y no toques nada.»), ["Lyra"]},
        {~s(Miro a Thane y a Vex. «Cubridme mientras abro la puerta.»), ["Thane", "Vex"]},
        {~s(Vex glances at Lyra. "Keep watching the treeline while I check the cart."), ["Lyra"]},
        {"I'll step back and ask Vex and Thane to take their next shots now.", ["Vex", "Thane"]},
        {"Le pido a Thane que vigile la escalera mientras reviso el cofre.", ["Thane"]},
        {~s(I tell Thane: "Hold the door."), ["Thane"]}
      ]

      for {text, expected} <- cases do
        assert CompanionOrders.addressed(text, names) == expected, text
      end
    end

    test "r11: a glance at a companion before a line said to an NPC, or a question, is not an order" do
      names = ["Vex", "Thane", "Lyra"]

      assert CompanionOrders.addressed(
               ~s(Miro a Thane y luego digo al capitán Joren: «Abrid la puerta.»),
               names
             ) == []

      assert CompanionOrders.addressed(~s(Le digo a Lyra: «¿Ves algo ahí abajo?»), names) == []

      assert CompanionOrders.addressed(
               "I ask Vex to tell me whether the tracks are fresh?",
               names
             ) == []
    end

    test "a question after the vocative is not an order, even with a later order-free sentence" do
      names = ["Vex", "Thane", "Lyra"]
      assert CompanionOrders.addressed("Thane, ¿vienes? Vamos.", names) == []

      assert CompanionOrders.addressed(
               ~s(Me giro. "Lyra, ¿lo ves? Thane, sujeta la cuerda."),
               names
             ) == ["Thane"]
    end

    test "the second companion is served after the first acts" do
      text = ~s(Vex dice: "Thane, vigila la puerta. Lyra, examina el anillo.")
      events = [action("Vex", text), turn("dm")]

      assert {"Thane", "Vex", "Thane, vigila la puerta."} =
               CompanionOrders.pending_in(events, state(), world())

      assert {"Lyra", "Vex", "Lyra, examina el anillo."} =
               CompanionOrders.pending_in(events ++ [turn("Thane"), turn("dm")], state(), world())
    end

    test "a fight starting or ending closes older orders" do
      for note <- ["⚔ El combate termina.", "⚔ Aparecen hostiles — el motor toma la iniciativa."] do
        events = [
          action("Vex", "Thane, cubre la puerta."),
          %{type: :system, actor: "system", payload: %{"note" => note}},
          turn("dm")
        ]

        assert CompanionOrders.pending_in(events, state(), world()) == nil
      end
    end
  end

  test "an ordered companion who is also answering is told the order allows rolls (r10 D #186)" do
    order = {"Vex", "Thane", "Vex, check the packed earth for tracks."}
    alias Dragonex.Game.Instructions

    plain = Instructions.companion_order_note(order, "Vex")
    answering = Instructions.companion_order_note(order, "Vex", true)

    assert plain =~ "hazlo ahora"
    refute plain =~ "prevalece"
    assert answering =~ "La orden prevalece sobre «no hagas tiradas»"
    assert Instructions.companion_order_note(order, "Lyra", true) == ""
  end

  describe "segment/3 (r11 C #270)" do
    @pcs ["Thane", "Lyra", "Vex"]

    test "keeps only the words aimed at the companion, not the speaker's own plan" do
      text =
        "Lyra se acerca al anillo. \"Thane, Vex, cubridme un momento. Quiero ver si ese anillo " <>
          "está hechizado. Yo lo examino con Mano de mago.\""

      assert CompanionOrders.segment(text, "Thane", @pcs) == "Thane, Vex, cubridme un momento."
      assert CompanionOrders.segment(text, "Vex", @pcs) == "Thane, Vex, cubridme un momento."
    end

    test "a short order keeps the next sentence unless it is aimed at someone else" do
      assert CompanionOrders.segment("Thane, al frente. Abre la puerta despacio.", "Thane", @pcs) ==
               "Thane, al frente. Abre la puerta despacio."

      assert CompanionOrders.segment("Thane, al frente. Lyra, detrás.", "Thane", @pcs) ==
               "Thane, al frente."
    end

    test "an informative first sentence keeps the request that follows it (r13 A)" do
      text =
        ~s(Da un paso lento hacia el cuenco y susurra: "Lyra, Vex, la esquirla está en mi bolsa. ) <>
          ~s(Voy a dejarla en el cuenco, pero tenéis que cubrirme desde la escalera por si esa cosa se lanza.")

      assert CompanionOrders.segment(text, "Lyra", @pcs) ==
               "Lyra, Vex, la esquirla está en mi bolsa. Voy a dejarla en el cuenco, pero " <>
                 "tenéis que cubrirme desde la escalera por si esa cosa se lanza."

      text =
        ~s(Susurra hacia la escalera: "Vex, Lyra, el hombre de abajo tiene la esquirla en la palma. ) <>
          ~s(Vex, baja con cuidado hasta él y mira si podemos sacársela. Yo vigilo aquí arriba.")

      assert CompanionOrders.segment(text, "Vex", @pcs) ==
               "Vex, Lyra, el hombre de abajo tiene la esquirla en la palma. " <>
                 "Vex, baja con cuidado hasta él y mira si podemos sacársela."

      assert CompanionOrders.segment(text, "Lyra", @pcs) ==
               "Vex, Lyra, el hombre de abajo tiene la esquirla en la palma."
    end

    test "a line opened by an NPC vocative or the speaker's preference is not the order (r14)" do
      assert CompanionOrders.segment(
               "Thane, cubre la puerta. Aldric, ¿qué viste anoche?",
               "Thane",
               @pcs
             ) == "Thane, cubre la puerta."

      assert CompanionOrders.segment(
               "Thane, cubre la puerta. Prefiero entrar yo primero.",
               "Thane",
               @pcs
             ) == "Thane, cubre la puerta."

      assert CompanionOrders.segment(
               "Thane, al frente. Luego, abre la puerta despacio.",
               "Thane",
               @pcs
             ) == "Thane, al frente. Luego, abre la puerta despacio."
    end

    test "in English «Mira,» is someone addressed, not «look» (r15 D)" do
      Dragonex.I18n.with_locale(:en, fn ->
        assert CompanionOrders.segment(
                 "Lyra, keep the lantern up. Mira, stay behind the sacks.",
                 "Lyra",
                 @pcs
               ) == "Lyra, keep the lantern up."
      end)
    end

    test "falls back to the whole text when the name is not addressed" do
      assert CompanionOrders.segment("Miro el pasillo.", "Thane", @pcs) == "Miro el pasillo."
    end
  end

  test "«X, you and Y» addresses both companions (r12 D #170)" do
    pcs = ["Thane", "Lyra", "Vex"]

    assert CompanionOrders.addressed("Lyra, you and Vex keep watch on the road.", pcs) == [
             "Lyra",
             "Vex"
           ]

    assert CompanionOrders.addressed("Lyra, tú y Vex, vigilad el camino.", pcs) == ["Lyra", "Vex"]
  end
end
