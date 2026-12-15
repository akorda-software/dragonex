defmodule DragonexWeb.GameLive.DiceTest do
  use ExUnit.Case, async: true
  import Phoenix.Component, only: [assign: 2]
  import Phoenix.LiveViewTest, only: [render_component: 2]
  alias DragonexWeb.GameLive.Dice

  defp entry,
    do: %{
      who: "Mara",
      reason: "Investigación",
      dice: [{20, 16}],
      total: 19,
      against: {:dc, 15},
      outcome: :success
    }

  defp socket do
    assign(%Phoenix.LiveView.Socket{},
      dice_hand: [],
      dice_groups: [],
      dice_show: false,
      dice_rolling: false,
      dice_token: 0,
      dice_flush_ref: nil,
      dice_hide_ref: nil,
      dice_hide_token: nil,
      dice_engine: "2d",
      dice_mode: "tray",
      viewer: "Mara"
    )
  end

  defp flushed do
    {:noreply, s} = Dice.group_landed(socket(), entry())
    {:noreply, s} = Dice.flush(s, s.assigns.dice_token)
    s
  end

  test "only the viewer's own roll takes the screen; others go to the tray" do
    {:noreply, mine} = Dice.group_landed(socket(), entry())
    assert mine.assigns.dice_mode == "modal"

    {:noreply, theirs} = Dice.group_landed(socket(), %{entry() | who: "goblin1"})
    assert theirs.assigns.dice_mode == "tray"

    html = render_component(&Dice.stage/1, show: true, mode: "tray", groups: [entry()])
    assert html =~ "dice-tray"
    assert html =~ ~s(role="status")
    # No focus capture and no backdrop dismissal while the player types.
    refute html =~ "phx-mounted"
    refute html =~ "phx-window-keydown"
    refute html =~ ~s(id="dice-close")

    modal = render_component(&Dice.stage/1, show: true, mode: "modal", groups: [entry()])
    assert modal =~ ~s(role="dialog")
    assert modal =~ ~s(id="dice-close")
    Dice.dismiss(%{}, mine)
    Dice.dismiss(%{}, theirs)
  end

  test "another roller starts a new burst; the same roller keeps attack and damage together" do
    {:noreply, attack} = Dice.group_landed(socket(), %{entry() | who: "goblin1"})
    {:noreply, damage} = Dice.group_landed(attack, %{entry() | who: "goblin1", dice: [{6, 4}]})
    assert length(damage.assigns.dice_groups) == 2
    assert length(damage.assigns.dice_hand) == 2

    {:noreply, next} = Dice.group_landed(damage, %{entry() | who: "goblin2", dice: [{20, 3}]})
    assert [%{who: "goblin2"}] = next.assigns.dice_groups
    assert [%{sides: 20, value: 3}] = next.assigns.dice_hand
    assert next.assigns.dice_mode == "tray"

    # Mid-burst, the viewer's own reaction upgrades the window to the modal.
    {:noreply, mine} = Dice.group_landed(next, entry())
    assert mine.assigns.dice_mode == "modal"
    Dice.dismiss(%{}, mine)
  end

  test "a close deadline cannot conceal a roll whose animation is still running" do
    s = flushed()
    assert s.assigns.dice_rolling
    assert {:noreply, ^s} = Dice.hide(s, s.assigns.dice_hide_token)
    Dice.dismiss(%{}, s)
  end

  test "settling cancels fallback; only its replacement generation may close" do
    s = flushed()
    old_ref = s.assigns.dice_hide_ref
    old_token = s.assigns.dice_hide_token
    {:noreply, settled} = Dice.settled(%{}, s)
    assert Process.read_timer(old_ref) == false
    assert is_reference(settled.assigns.dice_hide_token)
    refute old_token == settled.assigns.dice_hide_token
    assert {:noreply, ^settled} = Dice.hide(settled, old_token)
    assert {:noreply, ^settled} = Dice.animation_timeout(settled, old_token)
    {:noreply, closed} = Dice.hide(settled, settled.assigns.dice_hide_token)
    refute closed.assigns.dice_show
    Dice.dismiss(%{}, closed)
  end

  test "an already fired close from an earlier burst cannot hide the next group" do
    first = flushed()
    old_token = first.assigns.dice_hide_token
    {:noreply, next} = Dice.group_landed(first, %{entry() | dice: [{20, 9}], total: 12})
    assert {:noreply, ^next} = Dice.hide(next, old_token)
    assert next.assigns.dice_show
    assert length(next.assigns.dice_groups) == 2
    Dice.dismiss(%{}, next)
  end

  test "dismiss invalidates a cancelled flush already delivered to the mailbox" do
    {:noreply, open} = Dice.group_landed(socket(), entry())
    token = open.assigns.dice_token
    {:noreply, closed} = Dice.dismiss(%{}, open)
    refute closed.assigns.dice_token == token
    assert {:noreply, ^closed} = Dice.flush(closed, token)
  end

  test "a duplicate flush cannot push another tumble or renew its hold" do
    s = flushed()
    assert {:noreply, ^s} = Dice.flush(s, s.assigns.dice_token)
    Dice.dismiss(%{}, s)
  end

  test "client landing faces cannot replace the committed roll or its outcome" do
    s = flushed()
    {:noreply, landed} = Dice.landed(%{"values" => [1]}, s)
    assert landed.assigns.dice_hand == [%{sides: 20, value: 16}]
    assert landed.assigns.dice_groups == [entry()]
    refute landed.assigns.dice_rolling
    Dice.dismiss(%{}, landed)
  end

  test "a settle report carrying an earlier roll's nonce cannot reveal the next one" do
    first = flushed()
    old_nonce = first.assigns.dice_token
    {:noreply, next} = Dice.group_landed(first, %{entry() | dice: [{6, 5}], total: 5})
    {:noreply, next} = Dice.flush(next, next.assigns.dice_token)
    assert {:noreply, ^next} = Dice.settled(%{"nonce" => old_nonce}, next)
    assert {:noreply, ^next} = Dice.landed(%{"values" => [3], "nonce" => old_nonce}, next)
    assert next.assigns.dice_rolling

    {:noreply, done} = Dice.landed(%{"values" => [5], "nonce" => next.assigns.dice_token}, next)
    refute done.assigns.dice_rolling
    Dice.dismiss(%{}, done)
  end

  test "a missing hook reveals the committed result before its reading window closes" do
    s = flushed()
    ref = s.assigns.dice_hide_ref
    assert Process.read_timer(ref) > 9000
    old_token = s.assigns.dice_hide_token
    {:noreply, revealed} = Dice.animation_timeout(s, old_token)
    assert revealed.assigns.dice_show
    refute revealed.assigns.dice_rolling
    assert revealed.assigns.dice_hand == s.assigns.dice_hand
    assert revealed.assigns.dice_groups == s.assigns.dice_groups
    assert Process.read_timer(ref) == false
    refute revealed.assigns.dice_hide_token == old_token
    assert {:noreply, ^revealed} = Dice.hide(revealed, old_token)
    assert {:noreply, ^revealed} = Dice.animation_timeout(revealed, old_token)
    {:noreply, closed} = Dice.hide(revealed, revealed.assigns.dice_hide_token)
    refute closed.assigns.dice_show
    refute closed.assigns.dice_rolling
    assert closed.assigns.dice_groups == []
    assert closed.assigns.dice_hand == []
    assert closed.assigns.dice_flush_ref == nil
    assert closed.assigns.dice_hide_ref == nil
    assert closed.assigns.dice_hide_token == nil
    assert Process.read_timer(ref) == false
  end

  test "late hook callbacks after dismiss or before a new flush do not arm a hold" do
    s = flushed()
    timeout_token = s.assigns.dice_hide_token
    {:noreply, closed} = Dice.dismiss(%{}, s)
    assert {:noreply, ^closed} = Dice.settled(%{}, closed)
    assert {:noreply, ^closed} = Dice.landed(%{"values" => [20]}, closed)
    assert {:noreply, ^closed} = Dice.animation_timeout(closed, timeout_token)
    {:noreply, open} = Dice.group_landed(closed, entry())
    assert {:noreply, ^open} = Dice.settled(%{}, open)
    assert {:noreply, ^open} = Dice.landed(%{"values" => [1]}, open)
    assert {:noreply, ^open} = Dice.animation_timeout(open, timeout_token)
    Dice.dismiss(%{}, open)
  end

  test "an earlier animation deadline cannot reveal the next burst prematurely" do
    first = flushed()
    token = first.assigns.dice_hide_token
    {:noreply, next} = Dice.group_landed(first, %{entry() | dice: [{6, 5}], total: 5})
    {:noreply, next} = Dice.flush(next, next.assigns.dice_token)
    assert {:noreply, ^next} = Dice.animation_timeout(next, token)
    assert next.assigns.dice_rolling
    Dice.dismiss(%{}, next)
  end

  test "the real modal card shows DC or CA from the factual group" do
    json = %{
      "who" => "Mara",
      "dice" => [[20, 16]],
      "total" => 19,
      "against" => ["dc", 15],
      "outcome" => "success"
    }

    for {g, expected} <- [
          {entry(), "vs DC 15"},
          {Map.put(entry(), :against, {:ac, 14}), "vs CA 14"},
          {json, "vs DC 15"}
        ] do
      html = render_component(&Dice.group_card/1, g: g)

      assert html
             |> LazyHTML.from_fragment()
             |> LazyHTML.query(".dg-against")
             |> LazyHTML.text()
             |> String.trim() == expected

      assert html =~ "= 19"
    end
  end

  test "labelled keyboard dialog hides while its dic_ex renderer stays mounted" do
    for show <- [true, false] do
      html =
        render_component(&Dice.stage/1,
          show: show,
          rolling: false,
          hand: [],
          groups: [entry()],
          engine: "2d"
        )

      dom = LazyHTML.from_fragment(html)
      assert Enum.count(LazyHTML.query(dom, "#dice-dialog[role=dialog][aria-modal=true]")) == 1

      assert LazyHTML.attribute(LazyHTML.query(dom, "#dice-dialog"), "aria-hidden") == [
               to_string(not show)
             ]

      assert Enum.count(LazyHTML.query(dom, "#dice-stage-2d[phx-hook=DiceRoller2D]")) == 1
      assert Enum.count(LazyHTML.query(dom, "#dice-stage-2d-canvas[phx-update=ignore]")) == 1
      assert Enum.count(LazyHTML.query(dom, "#dice-overlay[phx-hook=DiceWindow]")) == 1
      assert Enum.count(LazyHTML.query(dom, "[data-dice-drag]")) == 1
      assert Enum.count(LazyHTML.query(dom, "[data-dice-reset]")) == 1
      assert Enum.count(LazyHTML.query(dom, "[data-dice-resize=se]")) == 1
      assert Enum.count(LazyHTML.query(dom, "#dice-stage-2d[data-palette]")) == 1
      assert Enum.count(LazyHTML.query(dom, "#dice-close")) == if(show, do: 1, else: 0)

      if show do
        assert Enum.count(
                 LazyHTML.query(dom, "[phx-window-keydown=dismiss_dice][phx-key=escape]")
               ) == 1

        assert html =~ "push_focus"
        assert html =~ "pop_focus"
      end
    end
  end

  test "manual roll request opens cup modal with ordered dice payload and post-throw group reveal keeps resting dice" do
    base =
      socket()
      |> assign(
        dice_engine: "3d",
        dice_roll_mode: "manual",
        dice_manual_request: nil,
        dice_manual_awaiting_cards: false
      )

    req = %{
      request_id: "req-123",
      who: "Mara",
      kind: :attack,
      reason: "ataque a goblin con espada larga",
      dice: [20, 4],
      engine: "3d",
      physical_3d: true,
      values: [1, 1]
    }

    {:noreply, open} = Dice.manual_roll_requested(base, req)
    assert open.assigns.dice_show == true
    assert open.assigns.dice_mode == "modal"
    assert open.assigns.dice_rolling == true
    assert open.assigns.dice_manual_request == req
    assert Process.read_timer(open.assigns.dice_hide_ref) > 35_000

    # Verify exact pushed event preserves [20, 4] order (NOT sorted [4, 20])
    assert [[event, payload]] = open.private[:live_temp][:push_events]
    assert event == "dic_ex:roll:dice-stage-3d"
    assert payload.roll_mode == "manual"
    assert payload.authoritative == false
    assert payload.manual_timeout_ms == 30_000
    assert Enum.map(payload.groups, & &1.sides) == [20, 4]

    # Manual prompt renders banner and skip-to-auto button (no backdrop dismiss)
    html =
      render_component(&Dice.stage/1,
        show: true,
        mode: "modal",
        rolling: true,
        hand: open.assigns.dice_hand,
        groups: [],
        engine: "3d",
        manual_request: req
      )

    assert html =~ "dice-manual-banner"
    assert html =~ "ataque a goblin con espada larga"
    assert html =~ "1d20 + 1d4"
    assert html =~ "dice-skip-manual"
    refute html =~ ~s(phx-click="dismiss_dice")

    # Client submits physical landed faces [17, 3]
    {:noreply, landed} =
      Dice.landed(%{"nonce" => open.assigns.dice_token, "values" => [17, 3]}, open)

    assert landed.assigns.dice_manual_request == nil
    assert landed.assigns.dice_manual_awaiting_cards == true
    assert landed.assigns.dice_rolling == false
    assert landed.assigns.dice_hand == [%{sides: 20, value: 17}, %{sides: 4, value: 3}]

    # Committed group card arrives: reveals card without re-tumbling
    committed = %{
      who: "Mara",
      reason: "ataque a goblin con espada larga",
      dice: [{20, 17}, {4, 3}],
      total: 25,
      against: {:ac, 15},
      outcome: :hit
    }

    {:noreply, revealed} = Dice.group_landed(landed, committed)
    assert revealed.assigns.dice_groups == [committed]
    assert revealed.assigns.dice_rolling == false
    assert revealed.assigns.dice_flush_ref == nil

    Dice.dismiss(%{}, revealed)
  end

  test "chained manual rolls keep prior committed cards without clobbering active cubilete or pushing mismatched result" do
    base =
      socket()
      |> assign(
        dice_engine: "3d",
        dice_roll_mode: "manual",
        dice_manual_request: nil,
        dice_manual_awaiting_cards: false
      )

    dmg_req = %{
      request_id: "req-dmg",
      who: "Mara",
      kind: :damage,
      reason: "daño de espada larga",
      dice: [8],
      engine: "3d",
      physical_3d: true,
      values: [1]
    }

    attack_committed = %{
      who: "Mara",
      reason: "ataque a goblin con espada larga",
      dice: [{20, 18}],
      total: 23,
      against: {:ac, 14},
      outcome: :hit
    }

    # Case 1: attack_committed arrives while damage cubilete is ALREADY open.
    # It must append the card without clobbering the active damage cubilete.
    {:noreply, open_dmg} = Dice.manual_roll_requested(base, dmg_req)
    {:noreply, with_ctx} = Dice.group_landed(open_dmg, attack_committed)
    assert with_ctx.assigns.dice_manual_request == dmg_req
    assert with_ctx.assigns.dice_groups == [attack_committed]
    assert with_ctx.assigns.dice_flush_ref == nil

    # Other player's background roll must be ignored while cubilete is active.
    {:noreply, still_open} = Dice.group_landed(with_ctx, %{entry() | who: "goblin1"})
    assert still_open.assigns.dice_manual_request == dmg_req
    assert still_open.assigns.dice_groups == [attack_committed]

    # Case 2: deferred tool commits BOTH attack [d20:18] and damage [d8:6] right
    # after damage landed. Only the matching [d8:6] entry pushes dic_ex:result.
    {:noreply, landed_dmg} =
      Dice.landed(%{"nonce" => open_dmg.assigns.dice_token, "values" => [6]}, open_dmg)

    landed_dmg = put_in(landed_dmg.private[:live_temp][:push_events], [])

    {:noreply, after_atk} = Dice.group_landed(landed_dmg, attack_committed)
    assert after_atk.assigns.dice_groups == [attack_committed]
    assert after_atk.private[:live_temp][:push_events] == []

    dmg_committed = %{
      who: "Mara",
      reason: "daño de espada larga",
      dice: [{8, 6}],
      total: 9,
      outcome: nil
    }

    {:noreply, after_dmg} = Dice.group_landed(after_atk, dmg_committed)
    assert after_dmg.assigns.dice_groups == [attack_committed, dmg_committed]
    assert [["dic_ex:result:dice-stage-3d", res]] = after_dmg.private[:live_temp][:push_events]
    assert res.groups == [%{sides: 8, rolls: [%{value: 6, kept: true}]}]

    Dice.dismiss(%{}, after_dmg)
  end
end
