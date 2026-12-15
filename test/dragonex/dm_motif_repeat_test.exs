defmodule Dragonex.DMMotifRepeatTest do
  use ExUnit.Case, async: true

  alias Dragonex.Game.Guardrails

  defp narrations(texts) do
    texts
    |> Enum.with_index(1)
    |> Enum.map(fn {text, seq} ->
      %{seq: seq, type: :narration, actor: "dm", payload: %{"text" => text}}
    end)
  end

  test "a motif recurring inside otherwise different narrations is spent" do
    texts = [
      "Mira señala el sendero. La luz del atardecer se apaga poco a poco.",
      "Un cuervo grazna sobre la valla.",
      "El viento agita la hierba y la luz del atardecer casi se ha ido.",
      "Thane encuentra huellas frescas junto al pozo.",
      "A lo lejos, la luz del atardecer se apaga deprisa tras las colinas."
    ]

    assert "luz atardecer" in Guardrails.repeated_motifs(Enum.reverse(texts))

    instruction = Guardrails.with_dm_anti_repeat(narrations(texts), "BASE")
    assert instruction =~ "MOTIVOS GASTADOS"
    assert instruction =~ "«luz atardecer»"
    assert String.ends_with?(instruction, "BASE")
  end

  test "names and what the player is following are not spent motifs" do
    texts = [
      "El guardia de Sable vigila la huella de barro junto al pozo.",
      "Un cuervo grazna. El guardia de Sable no se mueve de la huella de barro.",
      "Llueve. La huella de barro se borra mientras el guardia de Sable espera."
    ]

    action = %{
      seq: 0,
      type: :action,
      actor: "Thane",
      payload: %{"text" => "Sigo la huella de barro hasta el pozo."}
    }

    assert Guardrails.with_dm_anti_repeat([action | narrations(texts)], "BASE") == "BASE"
  end

  test "varied narrations and the scene opening do not trigger it" do
    texts = [
      "La luz del atardecer baña el molino.",
      "Un cuervo grazna sobre la valla.",
      "Thane encuentra huellas frescas junto al pozo.",
      "La molinera sale con una lámpara."
    ]

    assert Guardrails.with_dm_anti_repeat(narrations(texts), "BASE") == "BASE"

    opening = %{
      seq: 0,
      type: :narration,
      actor: "dm",
      payload: %{"text" => "La luz del atardecer baña el molino.", "kind" => "opening"}
    }

    events =
      [opening | narrations(["La luz del atardecer cae.", "Un cuervo grazna.", "Huellas."])]

    assert Guardrails.with_dm_anti_repeat(events, "BASE") == "BASE"
  end

  test "creature names and the scene's own places are not spent motifs (r10 B, F)" do
    texts = [
      "El lobo gris gruñe junto a las estacas del norte.",
      "Un cuervo grazna sobre la empalizada.",
      "El lobo gris rodea las estacas del norte, olfateando.",
      "Thane aprieta la empuñadura y respira hondo.",
      "Desde las estacas del norte, el lobo gris enseña los dientes."
    ]

    events = narrations(texts)
    assert Guardrails.with_dm_anti_repeat(events, "BASE") =~ "MOTIVOS GASTADOS"

    world = %Dragonex.World{
      characters: %{"Lobo gris" => Dragonex.Monsters.wolf(name: "Lobo gris")},
      scene: "Empalizada: las estacas del norte"
    }

    assert Guardrails.with_dm_anti_repeat(events, "BASE", world: world) == "BASE"
  end

  test "the scene's sensory description does not shelter the DM's own motifs (r12 C)" do
    texts = [
      "Las flores marchitas tiemblan junto a la hornacina.",
      "Un cuervo grazna sobre la valla.",
      "Lyra roza las flores marchitas con la punta del bastón.",
      "Thane encuentra huellas frescas junto al pozo.",
      "El olor de las flores marchitas llena la cripta del Rey Olvidado."
    ]

    world = %Dragonex.World{
      characters: %{},
      scene:
        "Al pie de la escalera de la cripta del Rey Olvidado, junto a la hornacina " <>
          "hay flores marchitas sobre la piedra."
    }

    instruction = Guardrails.with_dm_anti_repeat(narrations(texts), "BASE", world: world)
    assert instruction =~ "«flores marchitas»"
    refute instruction =~ "«rey olvidado»"
  end
end
