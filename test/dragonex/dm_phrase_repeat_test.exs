defmodule Dragonex.DMPhraseRepeatTest do
  use ExUnit.Case, async: true

  alias Dragonex.Game.Guardrails

  defp narrations(texts) do
    texts
    |> Enum.with_index(1)
    |> Enum.map(fn {text, seq} ->
      %{seq: seq, type: :narration, actor: "dm", payload: %{"text" => text}}
    end)
  end

  test "a sentence copied into a later, otherwise different beat is flagged (r12 C)" do
    texts = [
      "Del fondo de la cripta llega un golpe lento, como piedra contra piedra. Lyra alza el bastón.",
      "Un cuervo grazna sobre la valla.",
      "Thane se agacha junto al sarcófago y aparta el polvo de la tapa. " <>
        "Del fondo de la cripta llega un golpe lento, como piedra contra piedra."
    ]

    assert Guardrails.repeated_phrase(Enum.reverse(texts)) ==
             "Del fondo de la cripta llega un golpe lento como piedra contra piedra"

    instruction = Guardrails.with_dm_anti_repeat(narrations(texts), "BASE")
    assert instruction =~ "FRASE REPETIDA"
    assert instruction =~ "«Del fondo de la cripta llega un golpe lento"
    assert String.ends_with?(instruction, "BASE")
  end

  test "short shared fragments and repeats outside the latest narration are not flagged" do
    assert Guardrails.repeated_phrase([
             "Thane avanza hacia la puerta del molino con cuidado.",
             "Lyra mira la puerta del molino y duda."
           ]) == nil

    assert Guardrails.repeated_phrase([
             "Un cuervo grazna.",
             "La niebla baja despacio por el cauce del arroyo seco.",
             "La niebla baja despacio por el cauce del arroyo seco."
           ]) == nil

    assert Guardrails.repeated_phrase([]) == nil
  end
end
