defmodule Dragonex.ProgressionR10Test do
  @moduledoc """
  r10 top-10 #1: a deliberate set_scene is progress (the reviewer's rewording
  is not), two travel declarations in a row are owed an arrival, and a motif
  the player keeps naming is still flagged once the DM says it every line.
  """

  use ExUnit.Case, async: true

  alias Dragonex.{I18n, World}
  alias Dragonex.Game.{Guardrails, Instructions}

  defp action(seq, who, text),
    do: %{type: :action, actor: who, seq: seq, payload: %{"text" => text}}

  test "only a deliberate set_scene changes last_set_scene" do
    w = World.new()
    assert World.last_set_scene(w) == nil

    {:ok, w} = World.set_scene("un claro del bosque").(w)
    {:ok, w} = World.refresh_scene("un claro del bosque, con niebla").(w)
    assert World.last_set_scene(w) == "un claro del bosque"

    {:ok, w} = World.set_scene("la cabaña del encapuchado").(w)
    assert World.last_set_scene(w) == "la cabaña del encapuchado"

    # It survives the jsonb round trip.
    decoded =
      w
      |> Dragonex.Codec.encode()
      |> Jason.encode!()
      |> Jason.decode!()
      |> Dragonex.Codec.decode()

    assert World.last_set_scene(decoded) == "la cabaña del encapuchado"
  end

  test "two travel declarations in a row ask the DM for an arrival (r10 F)" do
    w = World.new()

    events = [
      action(1, "Vex", "Sigo el rastro hacia el norte, despacio, pegado a los helechos."),
      action(2, "Vex", "Seguimos las huellas de bota sin salir de la senda.")
    ]

    note = I18n.with_locale(:es, fn -> Instructions.travel_note(events, w) end)
    assert note =~ "VIAJE PENDIENTE"
    assert note =~ "set_scene"

    en = [
      action(1, "Vex", "I follow the tracks north."),
      action(2, "Vex", "We keep heading north along the trail.")
    ]

    assert I18n.with_locale(:en, fn -> Instructions.travel_note(en, w) end) =~ "set_scene"

    once = [action(1, "Vex", "Examino el anillo."), action(2, "Vex", "Sigo el rastro.")]
    assert I18n.with_locale(:es, fn -> Instructions.travel_note(once, w) end) == ""

    combat = %{w | phase: :combat}
    assert I18n.with_locale(:es, fn -> Instructions.travel_note(events, combat) end) == ""
  end

  test "stairs, a brook and a tunnel are travel too (r11 A, D)" do
    w = World.new()

    es = [
      action(1, "Thane", "Subo un peldaño, con la espada baja, sin pisar el polvo."),
      action(2, "Thane", "Subimos despacio por la escalera hasta el rellano.")
    ]

    assert I18n.with_locale(:es, fn -> Instructions.travel_note(es, w) end) =~ "VIAJE PENDIENTE"

    en = [
      action(1, "Thane", "Let's get her across the water before the rain gets worse."),
      action(2, "Thane", "We wade across the brook, Mira between us.")
    ]

    assert I18n.with_locale(:en, fn -> Instructions.travel_note(en, w) end) =~ "set_scene"
  end

  test "third person, infinitives, ledges and named destinations are travel (r12 A, D, F)" do
    w = World.new()

    es = [
      action(1, "Thane", "Thane sube hasta el siguiente escalón con el escudo por delante."),
      action(2, "Vex", "Quiero subir por el borde de la pendiente, pegado a los árboles.")
    ]

    assert I18n.with_locale(:es, fn -> Instructions.travel_note(es, w) end) =~ "VIAJE PENDIENTE"

    en = [
      action(1, "Thane", "Mira, we'll take you straight to the well and stay with you."),
      action(2, "Thane", "I keep pace beside the cart until we reach the village.")
    ]

    assert I18n.with_locale(:en, fn -> Instructions.travel_note(en, w) end) =~ "set_scene"

    still = [
      action(1, "Thane", "Thane mira el recodo sin moverse."),
      action(2, "Thane", "No cruzo el umbral todavía; Aldric, ¿qué hay arriba?")
    ]

    assert I18n.with_locale(:es, fn -> Instructions.travel_note(still, w) end) == ""
  end

  test "one declaration that names a destination is enough (r14)" do
    w = World.new()

    es = [action(1, "Vex", "Examino el anillo."), action(2, "Thane", "Vamos hacia el molino.")]
    note = I18n.with_locale(:es, fn -> Instructions.travel_note(es, w) end)
    assert note =~ "VIAJE PENDIENTE"
    refute note =~ "dos turnos"

    en = [action(1, "Thane", "We head back toward our camp before dark.")]
    assert I18n.with_locale(:en, fn -> Instructions.travel_note(en, w) end) =~ "set_scene"

    question = [action(1, "Vex", "¿Vamos hacia el molino?")]
    assert I18n.with_locale(:es, fn -> Instructions.travel_note(question, w) end) == ""
  end

  test "a shout at a door, an order to an NPC or a later plan is not travel (r15 A, D)" do
    w = World.new()

    es = [
      action(1, "Thane", "Miro el rellano."),
      action(2, "Thane", "Grito hacia la puerta: ¿quién anda ahí?")
    ]

    assert I18n.with_locale(:es, fn -> Instructions.travel_note(es, w) end) == ""

    en = [action(1, "Thane", "Mira, get down the ladder to the mill floor.")]
    assert I18n.with_locale(:en, fn -> Instructions.travel_note(en, w) end) == ""

    later = [action(1, "Thane", "Once you're clear of the loft, we'll start back toward town.")]
    assert I18n.with_locale(:en, fn -> Instructions.travel_note(later, w) end) == ""
  end

  test "a followed motif is spent once the DM says it in five of six lines" do
    followed = MapSet.new(["huellas", "norte"])
    line = "Las huellas norte se hunden en el barro."
    other = "La niebla cubre los helechos del claro."

    refute "huellas norte" in Guardrails.repeated_motifs(
             [line, line, line, other, other, other],
             followed
           )

    assert "huellas norte" in Guardrails.repeated_motifs(
             [line, line, line, line, line, other],
             followed
           )
  end

  describe "advance without a punishing spawn (r10 B #55, C #41)" do
    defp dice(reason, outcome),
      do: %{
        type: :dice,
        actor: "Vex",
        payload: %{"kind" => "check", "reason" => reason, "outcome" => outcome}
      }

    defp dm_turn, do: %{type: :turn, actor: "dm", payload: %{"kind" => "start"}}

    test "a successful stealth or a failed lore check this round removes option 5" do
      for d <- [dice("Stealth (DEX) check", "success"), dice("Arcano (INT)", "failure")] do
        events = [dm_turn(), d, dm_turn()]
        assert Instructions.threat_unfair?(events)

        text =
          I18n.with_locale(:es, fn ->
            Instructions.dm_advance_instruction(World.new(), no_threat: true)
          end)

        refute text =~ "spawn_monster"
      end

      refute Instructions.threat_unfair?([
               dm_turn(),
               dice("Stealth (DEX) check", "failure"),
               dm_turn()
             ])

      # An older round does not count.
      refute Instructions.threat_unfair?([
               dice("Stealth (DEX) check", "success"),
               dm_turn(),
               action(3, "Vex", "Miro."),
               dm_turn()
             ])

      assert I18n.with_locale(:es, fn -> Instructions.dm_advance_instruction(World.new(), []) end) =~
               "spawn_monster"
    end
  end
end
