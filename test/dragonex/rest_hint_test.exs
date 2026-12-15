defmodule Dragonex.RestHintTest do
  use ExUnit.Case, async: true

  alias Dragonex.{Archetypes, Rest, World}

  defp world(hp) do
    lyra = %{Archetypes.wizard() | hp: hp}

    {:ok, w} = World.add_character(lyra).(World.new())
    w
  end

  test "a short rest heals while a hurt PC has hit dice left" do
    w = world(2)
    assert Rest.short_rest_heals?(w)

    spent = put_in(w.rest_state, %{"Lyra" => %{"hit_dice_used" => 1}})
    refute Rest.short_rest_heals?(spent)
  end

  test "nobody hurt, nothing to heal" do
    w = world(Archetypes.wizard().max_hp)
    refute Rest.short_rest_heals?(w)
  end
end
