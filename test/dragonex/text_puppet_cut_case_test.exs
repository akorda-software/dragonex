defmodule Dragonex.TextPuppetCutCaseTest do
  # r6 E-119: cutting «Mientras Lyra se acerca…,» at the start of a sentence
  # left «…del borde. él observa…» in lowercase.
  use ExUnit.Case, async: true
  alias Dragonex.Text

  @opts [pc_names: ~w(Vex Lyra Thane), character_names: ~w(Vex Lyra Thane)]

  test "the main clause is recapitalised after a sentence-initial cut" do
    assert Text.scrub(
             "Las runas brillan en el borde. Mientras Lyra se acerca al altar, él observa el ritmo de la luz.",
             "dm",
             @opts
           ) == "Las runas brillan en el borde. Él observa el ritmo de la luz."
  end

  test "a cut between commas takes the leading comma with it" do
    assert Text.scrub(
             "El guardián, mientras Lyra se acerca al altar, observa el ritmo.",
             "dm",
             @opts
           ) ==
             "El guardián observa el ritmo."
  end

  test "the DM may narrate the outcome of what a human just declared" do
    text =
      "Lyra alza el libro de cuentas y lo aprieta contra el pecho. Arriba, el altillo sigue en silencio."

    assert Text.scrub(text, "dm", @opts ++ [resolving: ["Lyra"]]) == text

    assert Text.scrub(text, "dm", @opts) == "Arriba, el altillo sigue en silencio."

    # Another PC is still protected, and so is the declaring PC's voice.
    assert Text.scrub(
             "Thane desenvaina la espada. El viento sopla.",
             "dm",
             @opts ++ [resolving: ["Lyra"]]
           ) ==
             "El viento sopla."
  end
end
