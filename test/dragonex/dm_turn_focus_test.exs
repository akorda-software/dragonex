defmodule Dragonex.DMTurnFocusTest do
  use ExUnit.Case, async: true

  alias Dragonex.{DM, I18n, World}
  alias Dragonex.Game.Instructions

  for locale <- [:es, :en] do
    @locale locale

    test "the #{locale} DM gets the actor boundary and the publication order in a short role" do
      I18n.with_locale(@locale, fn ->
        role = DM.system_prompt()
        # Previously 21k characters before the bible, contract or tool schemas.
        assert String.length(role) < 10_000
        assert role =~ "\n14. "
        refute role =~ "\\n"
        refute role =~ "orc1"
        refute role =~ "EN CUALQUIER momento"
        refute role =~ "AT ANY time"

        for rule <- ~w(ability_check make_attack cast_spell roll_initiative update_fact
                       spawn_monster record_npc_statement final_result rest_party grant_item
                       remove_item record_item_round_trip first_aid leave_scene return_to_scene) do
          assert role =~ rule
        end

        if @locale == :es do
          assert role =~ "Deja las respuestas de PNJ"
          assert role =~ "Desarrolla lo que queda abierto"
        else
          assert role =~ "Leave NPC answers"
          assert role =~ "Develop the open parts"
        end
      end)
    end

    test "the #{locale} monster acts in its slot without exploration or epilogue instructions" do
      I18n.with_locale(@locale, fn ->
        monster = Instructions.dm_instruction("Aro")
        assert monster =~ "Aro"
        assert monster =~ if(@locale == :es, do: "su acción", else: "its action")

        assert Instructions.dm_instruction() =~ "ability_check"

        for str <- ["roll_initiative", "spawn_monster", "ability_check", "epílogo", "epilogue"] do
          refute monster =~ str
        end
      end)
    end

    test "the #{locale} reminders keep inventory, facts and hearsay distinct" do
      I18n.with_locale(@locale, fn ->
        world = %{World.new() | facts: ["Maribel afirma: «No vi a la barquera.»"]}
        inventory = Instructions.inventory_instruction(world, "dm")
        facts = Instructions.fact_instruction(world, "dm")
        sources = Instructions.testimony_instruction(world, "dm")

        assert inventory =~ "remove_item"
        assert inventory =~ "grant_item"
        assert facts =~ "update_fact"
        assert facts =~ "record_npc_statement"
        assert sources =~ if(@locale == :es, do: "sin confirmar", else: "unconfirmed")
        assert String.length(inventory <> facts <> sources) < 1_200
      end)
    end
  end
end
