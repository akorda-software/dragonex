defmodule Dragonex.InventoryToolDocTest do
  use ExUnit.Case, async: true

  # 1005/77 stored «book of accounts» in a Spanish table.
  test "the DM is told to name new scene objects as narrated, in the game language" do
    tool = Enum.find(Dragonex.DM.tools(), &(&1.name == "grant_item"))

    assert tool.description =~
             "name a new scene object exactly as narrated, in the language of the game"
  end

  # 1005/86 narrated «El encargo queda cumplido» without a durable fact.
  # r15 D-4: «the errand is complete» is table bookkeeping the scrubber drops;
  # the durable fact is who holds the item now and where.
  test "a confirmed delivery that fulfils a quest is to be recorded as a holder and place" do
    world = Dragonex.World.new()

    assert Dragonex.Game.Instructions.inventory_instruction(world, "dm") =~
             "registra con establish_fact quién tiene ahora el objeto y dónde"
  end
end
