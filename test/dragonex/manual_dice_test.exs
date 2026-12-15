defmodule Dragonex.ManualDiceTest do
  use ExUnit.Case, async: false
  @moduletag :capture_log

  import Dragonex.Test.Harness

  alias Dragonex.{Archetypes, Game, Games, Monsters}
  alias ExAgent.Models.Test

  setup do
    Dragonex.Test.Sandbox.start_shared!()
    :ok
  end

  defp combat_game(title) do
    {:ok, game} =
      Games.create_game(
        title: title,
        scene: "una arena de pruebas",
        roster: [
          {Archetypes.fighter(name: "Thane"), :human},
          {Monsters.goblin(name: "goblin1"), :ai}
        ],
        initiative: ["Thane", "goblin1"]
      )

    game
  end

  test "3D manual roll loads attack d20 and then crit 2d8 damage into the cubilete and commits real physical faces" do
    game = combat_game("manual 3d crit")

    # Fallback roller returns 2 (would miss AC 15), proving the real physical
    # values submitted by the player (20 -> crit, then [7, 8] -> 15 + mods)
    # actually drove the engine!
    pid =
      Dragonex.Test.GameFixture.start!(
        {Game,
         {game.id,
          [
            model: %Test{
              script: [
                tool_calls([
                  call("make_attack", %{
                    "attacker" => "Thane",
                    "target" => "goblin1",
                    "weapon" => "longsword"
                  })
                ]),
                narration("Thane descarga un golpe crítico sobre el goblin."),
                narration("El combate ha terminado.")
              ]
            },
            roller: fn _sides -> 2 end
          ]}}
      )

    assert :ok == Game.await(pid, &(&1.status == :waiting and &1.current == "Thane"), 5_000)
    assert :ok == Game.register_manual_dice(pid, "Thane", true, "3d")

    assert {:ok, :resolving} = Game.declare(pid, "Thane", "Ataco a goblin1 con mi espada larga.")

    # Step 1: Attack d20 cubilete request arrives with physical_3d: true
    assert_receive {:manual_roll_request, game_id, atk_req}, 5_000
    assert game_id == game.id
    assert atk_req.who == "Thane"
    assert atk_req.kind == :attack
    assert atk_req.dice == [20]
    assert atk_req.physical_3d == true

    # Player throws a natural 20 in 3D Rapier physics!
    assert :ok == Game.submit_manual_roll(pid, atk_req.request_id, [20])

    # Step 2: Because it was a natural 20 crit, damage cubilete immediately asks for 2d8!
    assert_receive {:manual_roll_request, ^game_id, dmg_req}, 5_000
    assert dmg_req.who == "Thane"
    assert dmg_req.kind == :damage
    assert dmg_req.dice == [8, 8]
    assert dmg_req.physical_3d == true

    # Player throws [7, 8] -> 15 + 3 (STR) + 2 (dueling) = 20 damage (kills 7 HP goblin!)
    assert :ok == Game.submit_manual_roll(pid, dmg_req.request_id, [7, 8])

    assert :ok ==
             Game.await(
               pid,
               fn s -> s.world.characters["goblin1"].hp == 0 end,
               5_000
             )

    dice_events =
      game.id
      |> Games.list_events()
      |> Enum.filter(&(&1.type == :dice))

    assert Enum.any?(
             dice_events,
             &(&1.payload["kind"] == "attack" and &1.payload["dice"] == [[20, 20]])
           )

    assert Enum.any?(
             dice_events,
             &(&1.payload["kind"] == "damage" and &1.payload["dice"] == [[8, 7], [8, 8]])
           )
  end

  test "2D manual roll waits for cup settle confirmation and commits server RNG values" do
    game = combat_game("manual 2d settle")

    pid =
      Dragonex.Test.GameFixture.start!(
        {Game,
         {game.id,
          [
            model: %Test{
              script: [
                tool_calls([
                  call("make_attack", %{
                    "attacker" => "Thane",
                    "target" => "goblin1",
                    "weapon" => "longsword"
                  })
                ]),
                narration("Thane falla el tajo."),
                narration("El goblin responde.")
              ]
            },
            roller: fn _sides -> 3 end
          ]}}
      )

    assert :ok == Game.await(pid, &(&1.status == :waiting and &1.current == "Thane"), 5_000)
    assert :ok == Game.register_manual_dice(pid, "Thane", true, "2d")
    assert {:ok, :resolving} = Game.declare(pid, "Thane", "Ataco a goblin1 con espada larga.")

    assert_receive {:manual_roll_request, _gid, req}, 5_000
    assert req.physical_3d == false
    assert req.dice == [20]
    assert req.values == [3]

    # Forged values in 2D are ignored; server uses authoritative RNG [3]
    assert :ok == Game.submit_manual_roll(pid, req.request_id, [20])

    assert :ok ==
             Game.await(
               pid,
               fn s ->
                 Enum.any?(s.events, &(&1.type == :dice and &1.payload["dice"] == [[20, 3]]))
               end,
               5_000
             )
  end

  test "out-of-bounds physical values or unauthorized caller cannot forge rolls" do
    game = combat_game("manual validation")

    pid =
      Dragonex.Test.GameFixture.start!(
        {Game,
         {game.id,
          [
            model: %Test{
              script: [
                tool_calls([
                  call("make_attack", %{
                    "attacker" => "Thane",
                    "target" => "goblin1",
                    "weapon" => "longsword"
                  })
                ]),
                narration("Thane intenta atacar.")
              ]
            },
            roller: fn _sides -> 4 end
          ]}}
      )

    assert :ok == Game.await(pid, &(&1.status == :waiting and &1.current == "Thane"), 5_000)
    assert :ok == Game.register_manual_dice(pid, "Thane", true, "3d")
    assert {:ok, :resolving} = Game.declare(pid, "Thane", "Ataco a goblin1.")

    assert_receive {:manual_roll_request, _gid, req}, 5_000

    # Another process cannot hijack this player's manual roll or unregister their tab
    other =
      Task.async(fn ->
        Game.register_manual_dice(pid, "Thane", false, "3d")
        Game.submit_manual_roll(pid, req.request_id, [20])
      end)

    assert {:error, :stale} == Task.await(other)

    # Out-of-bounds value (21 on d20) falls back to server RNG (4)
    assert :ok == Game.submit_manual_roll(pid, req.request_id, [21])

    assert :ok ==
             Game.await(
               pid,
               fn s ->
                 Enum.any?(s.events, &(&1.type == :dice and &1.payload["dice"] == [[20, 4]]))
               end,
               5_000
             )
  end

  test "disconnecting LiveView or safety timeout unblocks a pending manual roll cleanly" do
    game = combat_game("manual disconnect")

    pid =
      Dragonex.Test.GameFixture.start!(
        {Game,
         {game.id,
          [
            model: %Test{
              script: [
                tool_calls([
                  call("make_attack", %{
                    "attacker" => "Thane",
                    "target" => "goblin1",
                    "weapon" => "longsword"
                  })
                ]),
                narration("Thane ataca.")
              ]
            },
            roller: fn _sides -> 5 end,
            manual_roll_timeout_ms: 10_000
          ]}}
      )

    assert :ok == Game.await(pid, &(&1.status == :waiting and &1.current == "Thane"), 5_000)

    parent = self()

    {lv_sim, ref} =
      spawn_monitor(fn ->
        :ok = Game.register_manual_dice(pid, "Thane", true, "3d")
        send(parent, :registered)

        receive do
          {:manual_roll_request, _, req} ->
            send(parent, {:got_request, req.request_id})
            # Simulate browser tab dying mid-roll!
            exit(:normal)
        end
      end)

    assert_receive :registered, 2_000
    assert {:ok, :resolving} = Game.declare(pid, "Thane", "Ataco a goblin1.")
    assert_receive {:got_request, _req_id}, 5_000
    assert_receive {:DOWN, ^ref, :process, ^lv_sim, :normal}, 2_000

    # Game automatically falls back to server RNG (5) without waiting 10s!
    assert :ok ==
             Game.await(
               pid,
               fn s ->
                 Enum.any?(s.events, &(&1.type == :dice and &1.payload["dice"] == [[20, 5]]))
               end,
               3_000
             )
  end

  test "monster and AI companion rolls never open the human player's cubilete" do
    {:ok, game} =
      Games.create_game(
        title: "manual enemy auto",
        scene: "una arena de pruebas",
        roster: [
          {Archetypes.fighter(name: "Thane"), :human},
          {Monsters.goblin(name: "goblin1"), :ai}
        ],
        initiative: ["goblin1", "Thane"]
      )

    pid =
      Dragonex.Test.GameFixture.start!(
        {Game,
         {game.id,
          [
            model: %Test{
              script: [
                tool_calls([
                  call("make_attack", %{
                    "attacker" => "goblin1",
                    "target" => "Thane",
                    "weapon" => "scimitar"
                  })
                ]),
                narration("El goblin lanza un tajo rápido.")
              ]
            },
            roller: fn _sides -> 4 end
          ]}}
      )

    assert :ok == Game.register_manual_dice(pid, "Thane", true, "3d")
    assert :ok == Game.await(pid, &(&1.status == :waiting and &1.current == "Thane"), 5_000)

    # Goblin's attack rolled automatically without prompting Thane's cubilete
    refute_receive {:manual_roll_request, _, _}, 100
  end
end
