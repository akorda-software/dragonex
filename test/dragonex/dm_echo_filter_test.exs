defmodule Dragonex.DmEchoFilterTest do
  @moduledoc """
  r10: the DM re-narrated a consequence already on the table (or its own last
  beat) in ~15 of 32 cases. Sentences that restate one are dropped before the
  beat is saved; new content and pronoun antecedents stay.
  """

  use ExUnit.Case, async: true

  alias Dragonex.SpeechEcho
  alias Dragonex.Game.{Beats, Guardrails}
  alias Dragonex.Games.GameEvent

  @consequence_f "Vex recorre el barro junto a la piedra y los helechos, pero las huellas se mezclan con la hojarasca húmeda y no logra determinar si la pisada sigue cargando peso ni si el encapuchado dejó algo más. La niebla sigue espesa hacia el norte."
  @dm_f "La huella se pierde en el barro y la hojarasca, y no consigues saber si aquella pisada cargaba peso ni si el encapuchado dejó algo más. Desde la niebla del norte llega entonces un tintineo lento, como el de un cencerro gemelo al del corral, que se detiene de golpe."

  @consequence_d "Thane sets his shoulder under the nearest loose board and heaves, and with a crack of old wood it lifts free. Beneath it, a narrow earthen burrow tunnels away into the dark, its walls scored with claw marks, and the cold draft rises stronger through the gap."
  @dm_d "The loose board lifts free with a crack of old wood, and a narrow earthen burrow opens beneath the mill, its walls scored with claw marks. The cold draft rises stronger from the gap, and far down the tunnel the scraping pauses, then starts again."

  describe "fully_echoed?/2 (r14 D)" do
    test "a text that only restates the source is flagged; one with news is not" do
      assert SpeechEcho.fully_echoed?(@consequence_d, [@consequence_d])
      refute SpeechEcho.fully_echoed?(@dm_d, [@consequence_d])
      refute SpeechEcho.fully_echoed?(@dm_d, [])
    end

    test "a fully echoed speech is sent back once per beat, then published" do
      {:ok, recorder} = Dragonex.RollLog.start()

      deps = %{
        roll_log: %Dragonex.RollLog{recorder: recorder},
        beat: %{game_id: 1, turn_id: "t", actor: "dm", echo_of: [@consequence_d]}
      }

      Dragonex.I18n.with_locale(:en, fn ->
        assert {:error, :echoed_speech} =
                 Dragonex.Events.prepare_speech(deps, @consequence_d, true)

        assert {:ok, text, _} = Dragonex.Events.prepare_speech(deps, @consequence_d, true)
        assert text =~ "loose board"

        retried = put_in(deps, [:beat, :narration_retries], 1)
        {:ok, fresh} = Dragonex.RollLog.start()
        retried = %{retried | roll_log: %Dragonex.RollLog{recorder: fresh}}
        assert {:ok, _, _} = Dragonex.Events.prepare_speech(retried, @consequence_d, true)
      end)
    end
  end

  describe "drop_echoed_sentences/2" do
    test "a restated consequence goes and the new beat stays (r10 F #278, D #156)" do
      assert SpeechEcho.drop_echoed_sentences(@dm_f, [@consequence_f]) ==
               "Desde la niebla del norte llega entonces un tintineo lento, como el de un cencerro gemelo al del corral, que se detiene de golpe."

      assert SpeechEcho.drop_echoed_sentences(@dm_d, [@consequence_d]) ==
               "The cold draft rises stronger from the gap, and far down the tunnel the scraping pauses, then starts again."
    end

    test "a text that is all echo is kept whole, and no sources change nothing" do
      assert SpeechEcho.drop_echoed_sentences(@consequence_f, [@consequence_f]) == @consequence_f
      assert SpeechEcho.drop_echoed_sentences(@dm_f, []) == @dm_f
    end

    test "a sentence opening on a pronoun keeps its antecedent (r10 A #87)" do
      source =
        "En la ventana estrecha, la silueta pálida de Aldric gira la cabeza despacio, sin prisa, hacia la puerta."

      text =
        "La silueta pálida de Aldric, tras la ventana estrecha, gira la cabeza despacio hacia la puerta. " <>
          "Sus labios se mueven sin sonido. Una escalera de caracol desciende hacia la oscuridad."

      assert SpeechEcho.drop_echoed_sentences(text, [source]) == text
    end

    test "a sentence pointing back with a demonstrative keeps its antecedent (r13 C #317)" do
      source =
        "Lyra pasa los dedos por la pared del fondo y nota que la piedra está tallada en hueco, como una puerta falsa."

      text =
        "Lyra nota que la piedra de la pared del fondo está tallada en hueco, como una puerta falsa. " <>
          "La piedra de esa pared vibra con un zumbido grave."

      assert SpeechEcho.drop_echoed_sentences(text, [source]) == text
    end

    test "sharing scene nouns is not an echo" do
      source =
        "Entre los helechos, el rastro de bota se detiene junto a una piedra cubierta de musgo."

      text = "Entre los helechos algo se mueve. Un aullido responde desde la piedra."
      assert SpeechEcho.drop_echoed_sentences(text, [source]) == text
    end
  end

  defp narration(seq, actor, turn, text, kind \\ nil) do
    payload = %{"text" => text, "turn_id" => turn}
    payload = if kind, do: Map.put(payload, "kind", kind), else: payload
    %GameEvent{seq: seq, type: :narration, actor: actor, payload: payload}
  end

  describe "dm_echo_sources/3" do
    test "the consequences since the DM's last beat, and that beat" do
      events = [
        narration(1, "dm", "d0", "Old beat."),
        narration(2, "dm", "d1", "Last DM beat."),
        narration(3, "Thane", "t1", "Busco huellas.", "human_declaration"),
        narration(4, "dm", "t1", "Thane busca huellas y no encuentra nada.", "consequence"),
        narration(5, "Lyra", "l1", "Lyra mira alrededor.")
      ]

      assert Beats.dm_echo_sources("dm", "d2", events) ==
               ["Last DM beat.", "Thane busca huellas y no encuentra nada."]

      assert Beats.dm_echo_sources("Lyra", "l2", events) == []
      # Its own turn (a retry) is not a source.
      assert Beats.dm_echo_sources("dm", "d1", Enum.take(events, 2)) == ["Old beat."]
    end
  end

  describe "post-combat limbo fires once (r10 B #82/#88)" do
    defp note(seq, text),
      do: %GameEvent{seq: seq, type: :system, actor: "system", payload: %{"note" => text}}

    defp dm_turn(seq),
      do: %GameEvent{seq: seq, type: :turn, actor: "dm", payload: %{"kind" => "start"}}

    test "the first DM turn after the end hears it, the second does not" do
      ended = note(1, "⚔ El combate termina.")
      assert Guardrails.post_combat_limbo?([ended, dm_turn(2)])

      refute Guardrails.post_combat_limbo?([
               ended,
               dm_turn(2),
               narration(3, "dm", "d", "Silencio."),
               dm_turn(4)
             ])
    end
  end

  describe "declared attack or spell (r10 D #174, E #253)" do
    test "loose papers and a glance are not an attack; healing and prayer count" do
      for text <- [
            "I gather the loose papers from the desk.",
            "Le lanzo una mirada a Thane.",
            "We sit by the fire and wait."
          ] do
        refute Dragonex.Events.declares_attack_or_spell?(text), text
      end

      for text <- [
            "I loose an arrow at the orc.",
            "I fire at the sentry.",
            "Lanzo un rayo de escarcha al esqueleto.",
            "Curo a Vex con mis manos.",
            "I pray over Lyra to heal her wound.",
            "Ataco al goblin."
          ] do
        assert Dragonex.Events.declares_attack_or_spell?(text), text
      end
    end
  end

  test "a sentence naming someone the source never named is news, not an echo (r11 F #321)" do
    source =
      "El hacha del orco desciende con fuerza brutal sobre el cuerpo inmóvil de Vex, y el silencio que queda en el umbral es espeso como la niebla."

    text =
      "El hacha del orco cae con una fuerza brutal sobre el umbral y se hunde en el cuerpo de Lyra, que no se levanta. " <>
        "El silencio que sigue es espeso, roto solo por el goteo de la galería y el jadeo de la bestia herida, que sigue vigilando la entrada desde la cámara."

    assert Dragonex.SpeechEcho.drop_echoed_sentences(text, [source]) =~ "cuerpo de Lyra"
  end
end
