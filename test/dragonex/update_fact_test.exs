defmodule Dragonex.UpdateFactTest do
  use ExUnit.Case, async: true

  alias Dragonex.World

  defp world(facts), do: %{World.new() | facts: facts}

  test "a stale fact is rewritten in place, matched without case or final period" do
    w = world(["El anciano se llama Aldric.", "El arcón azul del altillo sigue sin abrir."])

    assert {:ok, next} =
             World.update_fact(
               "el arcón azul del altillo sigue sin abrir",
               "El arcón azul del altillo está abierto y vacío."
             ).(w)

    assert next.facts == [
             "El anciano se llama Aldric.",
             "El arcón azul del altillo está abierto y vacío."
           ]
  end

  test "a blank replacement or an existing duplicate drops the stale fact" do
    w = world(["A", "B", "C"])
    assert {:ok, %{facts: ["A", "C"]}} = World.update_fact("B", " ").(w)
    assert {:ok, %{facts: ["A", "C"]}} = World.update_fact("B", "C").(w)
  end

  test "an unknown fact is rejected without changing the world" do
    assert {:error, message} = World.update_fact("Nada parecido", "X").(world(["A"]))
    assert message =~ "copia el hecho"
  end
end
