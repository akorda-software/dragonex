defmodule DragonexWeb.GameLive.Dice do
  @moduledoc """
  The dice overlay FSM — modal tumble, interactive manual cup (cubilete),
  and labeled roll-group cards.

  Extracted from `DragonexWeb.GameLive.Show`. Owns the dice assigns' state
  machine:

    * **Auto mode**: groups arriving within a debounce window coalesce into one
      tumble, the dic_ex hooks (2D theatre or 3D physics) report settle/land,
      and the overlay auto-hides after a hold window.
    * **Manual mode (cubilete)**: when the player's own character must roll,
      `Dragonex.Game` pauses that roll group and sends `{:manual_roll_request, ...}`
      to their LiveView. The movable/resizable dice window opens pre-loaded
      with the exact dice in the cubilete; the player shakes and lowers/tips
      the cup to pour them onto the table. In 3D mode (`authoritative: false`),
      the physical landed faces become the real roll outcome (validated
      server-side); in 2D mode, pouring the cup triggers and reveals the roll.
  """

  use Phoenix.Component
  use Gettext, backend: Dragonex.Gettext

  import Phoenix.LiveView, only: [push_event: 3]

  alias Dragonex.Game
  alias DragonexWeb.GameLive.RollFormat
  alias Phoenix.LiveView.JS

  # Coalesce dice that arrive within this window into one tumble (an action
  # rolls several dice back-to-back). Then hold the result this long after the
  # dice settle before auto-hiding the overlay.
  @dice_debounce_ms 140
  @dice_hold_ms 2600
  @manual_hold_ms 3400
  @dice_animation_timeout_ms 10_000
  @manual_cup_timeout_ms 30_000
  @manual_animation_timeout_ms 42_000

  # High-contrast parchment dice on dark dungeon stone so 3D and 2D faces stay
  # immediately legible against the table background.
  @dice_palette Jason.encode!(%{
                  face: "#f1e2be",
                  sheen: "#fff5d8",
                  faceEdge: "#2a1f3d",
                  pip: "#1c1129",
                  pipShadow: "#b79964",
                  border: "#6b5d92"
                })

  # ---------------------------------------------------------------- events

  def dismiss(_params, socket, game_pid \\ nil) do
    if ref = socket.assigns[:dice_flush_ref], do: Process.cancel_timer(ref)
    if ref = socket.assigns[:dice_hide_ref], do: Process.cancel_timer(ref)

    if req = socket.assigns[:dice_manual_request] do
      if is_pid(game_pid), do: safe_cancel_manual(game_pid, req.request_id)
    end

    {:noreply,
     socket
     |> assign(
       dice_show: false,
       dice_rolling: false,
       dice_hand: [],
       dice_groups: [],
       dice_manual_request: nil,
       dice_manual_awaiting_cards: false,
       dice_token: socket.assigns.dice_token + 1,
       dice_flush_ref: nil,
       dice_hide_ref: nil,
       dice_hide_token: nil
     )}
  end

  def skip_manual(socket, game_pid \\ nil) do
    case socket.assigns[:dice_manual_request] do
      nil ->
        {:noreply, socket}

      req ->
        if is_pid(game_pid), do: safe_cancel_manual(game_pid, req.request_id)
        if ref = socket.assigns[:dice_hide_ref], do: Process.cancel_timer(ref)

        {:noreply,
         socket
         |> assign(
           dice_show: false,
           dice_rolling: false,
           dice_hand: [],
           dice_groups: [],
           dice_manual_request: nil,
           dice_manual_awaiting_cards: false,
           dice_token: socket.assigns.dice_token + 1,
           dice_flush_ref: nil,
           dice_hide_ref: nil,
           dice_hide_token: nil
         )}
    end
  end

  # The 2D hook reports every die finished its settle animation; reveal the
  # total and schedule auto-hide (or submit the manual roll to the Game).
  def settled(params, socket, game_pid \\ nil)

  def settled(
        params,
        %{
          assigns: %{
            dice_show: true,
            dice_rolling: true,
            dice_flush_ref: nil,
            dice_manual_request: %{} = req
          }
        } = socket,
        game_pid
      ) do
    if current_nonce?(params, socket) do
      if is_pid(game_pid), do: safe_submit_manual(game_pid, req.request_id, :settled)

      {:noreply,
       socket
       |> assign(
         dice_rolling: false,
         dice_manual_request: nil,
         dice_manual_awaiting_cards: true
       )
       |> schedule_timer(:hide_dice, 6_000)}
    else
      {:noreply, socket}
    end
  end

  def settled(
        params,
        %{assigns: %{dice_show: true, dice_rolling: true, dice_flush_ref: nil}} = socket,
        _game_pid
      ) do
    if current_nonce?(params, socket) do
      {:noreply, socket |> assign(dice_rolling: false) |> schedule_hide()}
    else
      {:noreply, socket}
    end
  end

  def settled(_params, socket, _game_pid), do: {:noreply, socket}

  # Client 3D physics reports landed faces. In Auto mode, the committed engine
  # roll remains authoritative; in Manual 3D physical mode, the landed values
  # are submitted to `Dragonex.Game` for validation and rule resolution.
  def landed(params, socket, game_pid \\ nil)

  def landed(
        params,
        %{
          assigns: %{
            dice_show: true,
            dice_rolling: true,
            dice_flush_ref: nil,
            dice_manual_request: %{} = req
          }
        } = socket,
        game_pid
      ) do
    if current_nonce?(params, socket) do
      values =
        if req.physical_3d and is_map(params) and is_list(params["values"]),
          do: params["values"],
          else: :settled

      if is_pid(game_pid), do: safe_submit_manual(game_pid, req.request_id, values)

      hand =
        if is_list(values) and length(values) == length(req.dice) do
          Enum.zip(req.dice, values)
          |> Enum.map(fn {s, v} -> %{sides: s, value: v} end)
        else
          socket.assigns.dice_hand
        end

      {:noreply,
       socket
       |> assign(
         dice_rolling: false,
         dice_hand: hand,
         dice_manual_request: nil,
         dice_manual_awaiting_cards: true
       )
       |> schedule_timer(:hide_dice, 6_000)}
    else
      {:noreply, socket}
    end
  end

  def landed(params, socket, game_pid), do: settled(params, socket, game_pid)

  # ------------------------------------------------------------------- info

  @doc """
  `Dragonex.Game` paused a roll group belonging to this viewer and requested a
  manual cubilete throw. Opens the movable/resizable dice window pre-loaded
  with the exact dice required and pushes `dic_ex:roll:<stage_id>` in manual
  mode.
  """
  def manual_roll_requested(socket, req) do
    if ref = socket.assigns[:dice_flush_ref], do: Process.cancel_timer(ref)
    if ref = socket.assigns[:dice_hide_ref], do: Process.cancel_timer(ref)

    engine = effective_engine(socket.assigns[:dice_engine])
    token = socket.assigns.dice_token + 1

    hand =
      Enum.zip(req.dice, req.values)
      |> Enum.map(fn {s, v} -> %{sides: s, value: v} end)

    payload =
      dice_payload(hand,
        authoritative: not req.physical_3d,
        roll_mode: "manual",
        manual_timeout_ms: @manual_cup_timeout_ms,
        cup_hint: dgettext("ui", "Agita el cubilete y bájalo para lanzar"),
        release_label: dgettext("ui", "Lanzar dados")
      )
      |> Map.put(:nonce, token)

    prev_groups =
      if socket.assigns[:dice_show] == true and
           socket.assigns[:dice_manual_awaiting_cards] == true do
        Enum.take(socket.assigns[:dice_groups] || [], -2)
      else
        []
      end

    {:noreply,
     socket
     |> assign(
       dice_hand: hand,
       dice_groups: prev_groups,
       dice_show: true,
       dice_mode: "modal",
       dice_rolling: true,
       dice_manual_request: req,
       dice_manual_awaiting_cards: false,
       dice_token: token,
       dice_flush_ref: nil,
       dice_hide_ref: nil,
       dice_hide_token: nil
     )
     |> schedule_timer(:dice_animation_timeout, @manual_animation_timeout_ms)
     |> push_event("dic_ex:roll:#{stage_id(engine)}", payload)}
  end

  # A roll GROUP landed (RollLog on_close / RuleCheckpoint commit).
  # If this viewer just threw these exact dice manually in the cubilete, show
  # the committed outcome card right under their resting physical dice without
  # re-rolling the stage. Otherwise, coalesce and tumble as usual.
  def group_landed(socket, entry) do
    new_hand =
      Enum.map(entry["dice"] || entry[:dice] || [], fn
        [s, v] -> %{sides: s, value: v}
        {s, v} -> %{sides: s, value: v}
      end)

    mine? = roller(entry) == socket.assigns[:viewer]

    cond do
      socket.assigns[:dice_manual_request] != nil ->
        # A manual cubilete throw is currently open. Never clobber it; if a
        # prior roll of the same viewer just committed (e.g. attack hit right
        # before the damage cubilete), show its card underneath as context.
        if mine? do
          groups = Enum.take((socket.assigns[:dice_groups] || []) ++ [entry], -3)
          {:noreply, assign(socket, dice_groups: groups)}
        else
          {:noreply, socket}
        end

      mine? and socket.assigns[:dice_manual_awaiting_cards] == true and
          socket.assigns[:dice_show] == true ->
        groups = socket.assigns.dice_groups ++ [entry]
        engine = effective_engine(socket.assigns[:dice_engine])

        same_dice? =
          new_hand != [] and
            Enum.map(new_hand, &{&1.sides, &1.value}) ==
              Enum.map(socket.assigns.dice_hand, &{&1.sides, &1.value})

        # Update kept/dropped presentation on the already-landed dice without
        # starting another tumble, only when the entry matches the resting hand.
        socket =
          if same_dice? do
            result_payload =
              dice_payload(new_hand, authoritative: true)
              |> Map.put(:nonce, socket.assigns.dice_token)

            push_event(socket, "dic_ex:result:#{stage_id(engine)}", result_payload)
          else
            socket
          end

        {:noreply,
         socket
         |> assign(
           dice_groups: groups,
           dice_rolling: false,
           dice_mode: "modal"
         )
         |> schedule_timer(:hide_dice, @manual_hold_ms)}

      true ->
        fresh? =
          not socket.assigns.dice_show or
            roller(List.last(socket.assigns.dice_groups)) != roller(entry)

        {hand, groups} =
          if fresh?,
            do: {new_hand, [entry]},
            else: {socket.assigns.dice_hand ++ new_hand, socket.assigns.dice_groups ++ [entry]}

        mode =
          if mine? or (not fresh? and socket.assigns[:dice_mode] == "modal"),
            do: "modal",
            else: "tray"

        if ref = socket.assigns[:dice_flush_ref], do: Process.cancel_timer(ref)
        if ref = socket.assigns[:dice_hide_ref], do: Process.cancel_timer(ref)

        token = socket.assigns.dice_token + 1
        flush_ref = Process.send_after(self(), {:flush_dice, token}, @dice_debounce_ms)

        {:noreply,
         socket
         |> assign(
           dice_hand: hand,
           dice_groups: groups,
           dice_show: true,
           dice_mode: mode,
           dice_rolling: true,
           dice_manual_request: nil,
           dice_manual_awaiting_cards: false,
           dice_token: token,
           dice_flush_ref: flush_ref,
           dice_hide_ref: nil,
           dice_hide_token: nil
         )}
    end
  end

  # Flush the accumulated hand to the dic_ex hook as one tumble event.
  def flush(
        %{assigns: %{dice_token: token, dice_show: true, dice_flush_ref: ref}} = socket,
        token
      )
      when is_reference(ref) do
    Process.cancel_timer(ref)
    payload = Map.put(dice_payload(socket.assigns.dice_hand), :nonce, token)

    {:noreply,
     socket
     |> assign(dice_rolling: true, dice_flush_ref: nil)
     |> schedule_animation_timeout()
     |> push_event(
       "dic_ex:roll:#{stage_id(effective_engine(socket.assigns.dice_engine))}",
       payload
     )}
  end

  def flush(socket, _stale_token), do: {:noreply, socket}

  # If the renderer fails to acknowledge, reveal the committed cards anyway
  # (or cancel the stalled manual roll so the engine falls back to RNG).
  def animation_timeout(socket, token, game_pid \\ nil)

  def animation_timeout(
        %{
          assigns: %{
            dice_hide_token: token,
            dice_show: true,
            dice_rolling: true,
            dice_manual_request: %{} = req
          }
        } = socket,
        token,
        game_pid
      )
      when is_reference(token) do
    if is_pid(game_pid), do: safe_cancel_manual(game_pid, req.request_id)

    {:noreply,
     socket
     |> assign(
       dice_rolling: false,
       dice_manual_request: nil,
       dice_manual_awaiting_cards: true
     )
     |> schedule_timer(:hide_dice, @manual_hold_ms)}
  end

  def animation_timeout(
        %{assigns: %{dice_hide_token: token, dice_show: true, dice_rolling: true}} = socket,
        token,
        _game_pid
      )
      when is_reference(token),
      do: settled(%{"nonce" => socket.assigns.dice_token}, socket)

  def animation_timeout(socket, _stale_token, _game_pid), do: {:noreply, socket}

  def hide(
        %{assigns: %{dice_hide_token: token, dice_show: true, dice_rolling: false}} = socket,
        token
      )
      when is_reference(token),
      do: dismiss(%{}, socket)

  def hide(socket, _stale_token), do: {:noreply, socket}
  def hide(socket), do: {:noreply, socket}

  defp safe_submit_manual(pid, request_id, values) do
    Game.submit_manual_roll(pid, request_id, values)
  catch
    :exit, _ -> :ok
  end

  defp safe_cancel_manual(pid, request_id) do
    Game.cancel_manual_roll(pid, request_id)
  catch
    :exit, _ -> :ok
  end

  defp roller(nil), do: nil
  defp roller(entry), do: entry["who"] || entry[:who]

  defp current_nonce?(params, socket) do
    case params do
      %{"nonce" => nonce} when not is_nil(nonce) -> nonce == socket.assigns.dice_token
      _ -> true
    end
  end

  defp schedule_hide(socket) do
    schedule_timer(socket, :hide_dice, @dice_hold_ms)
  end

  defp schedule_animation_timeout(socket) do
    schedule_timer(socket, :dice_animation_timeout, @dice_animation_timeout_ms)
  end

  defp schedule_timer(socket, message, timeout) do
    if ref = socket.assigns[:dice_hide_ref], do: Process.cancel_timer(ref)
    token = make_ref()
    ref = Process.send_after(self(), {message, token}, timeout)
    assign(socket, dice_hide_ref: ref, dice_hide_token: token)
  end

  # ----------------------------------------------------------- dice helpers

  defp capabilities do
    if Code.ensure_loaded?(DicEx) and function_exported?(DicEx, :renderer_capabilities, 0) do
      apply(DicEx, :renderer_capabilities, [])
    else
      %{}
    end
  end

  @doc "Whether the installed package can reveal the engine's committed faces in 3D."
  def three_d_available? do
    match?(%{authoritative_3d: true}, capabilities())
  end

  @doc "Whether the installed package supports interactive manual cup rolling for `engine`."
  def manual_cup_available?("3d"), do: match?(%{manual_3d: true}, capabilities())
  def manual_cup_available?("2d"), do: match?(%{manual_2d: true}, capabilities())

  def manual_cup_available?(_),
    do: manual_cup_available?("3d") or manual_cup_available?("2d")

  @doc "Resolve a saved/view preference to the mode supported by the installed package."
  def effective_engine("3d"), do: if(three_d_available?(), do: "3d", else: "2d")
  def effective_engine(_), do: "2d"

  @doc "Resolve auto/manual throw preference against the installed renderer's capabilities."
  def effective_roll_mode("manual", engine) do
    if manual_cup_available?(effective_engine(engine)), do: "manual", else: "auto"
  end

  def effective_roll_mode(_, _engine), do: "auto"

  defp dice_hook("3d"), do: "DiceRoller"
  defp dice_hook(_), do: "DiceRoller2D"

  defp stage_id("3d"), do: "dice-stage-3d"
  defp stage_id(_), do: "dice-stage-2d"

  # Builds the roll payload the dic_ex hooks expect. Uses `Enum.chunk_by/2`
  # instead of `Enum.group_by/2` so the flat order of dice in `groups` stays
  # 1:1 with `hand` (essential when `dic_ex:landed` returns `values` in order).
  defp dice_payload(hand, opts \\ []) do
    groups =
      hand
      |> Enum.chunk_by(& &1.sides)
      |> Enum.map(fn dice ->
        sides = hd(dice).sides
        %{sides: sides, rolls: Enum.map(dice, &%{value: &1.value, kept: true})}
      end)

    base = %{
      expression: dice_label(hand),
      total: dice_total(hand),
      groups: groups,
      authoritative: Keyword.get(opts, :authoritative, true)
    }

    base
    |> maybe_put(:roll_mode, Keyword.get(opts, :roll_mode))
    |> maybe_put(:manual_timeout_ms, Keyword.get(opts, :manual_timeout_ms))
    |> maybe_put(:cup_hint, Keyword.get(opts, :cup_hint))
    |> maybe_put(:release_label, Keyword.get(opts, :release_label))
  end

  defp maybe_put(map, _key, nil), do: map
  defp maybe_put(map, key, value), do: Map.put(map, key, value)

  defp dice_entries(hand) do
    hand
    |> Enum.with_index(1)
    |> Enum.map(fn {%{sides: sides, value: value}, index} ->
      %{index: index, label: "d#{sides}", value: value}
    end)
  end

  defp dice_total(hand), do: Enum.sum(Enum.map(hand, & &1.value))

  # "d20 + 2d6 + ..." style label from the accumulated hand.
  defp dice_label(hand) do
    hand
    |> Enum.chunk_by(& &1.sides)
    |> Enum.map_join(" + ", fn dice ->
      sides = hd(dice).sides
      n = length(dice)
      if n == 1, do: "d#{sides}", else: "#{n}d#{sides}"
    end)
  end

  defp manual_dice_notation(%{dice: dice}) when is_list(dice) do
    dice
    |> Enum.chunk_by(& &1)
    |> Enum.map_join(" + ", fn group ->
      sides = hd(group)
      n = length(group)
      if n == 1, do: "1d#{sides}", else: "#{n}d#{sides}"
    end)
  end

  defp manual_dice_notation(_), do: ""

  # -------------------------------------------------------- controls & pickers

  attr(:engine, :string, default: "2d")
  attr(:rolling, :boolean, default: false)

  def engine_control(assigns) do
    assigns =
      assign(assigns, engine: effective_engine(assigns.engine), available: three_d_available?())

    ~H"""
    <button :if={@available} class="ctl-btn" phx-click="toggle_dice_engine" disabled={@rolling}
      aria-label={dgettext("ui", "Dados %{engine}. Cambiar a %{other}.", engine: String.upcase(@engine), other: if(@engine == "3d", do: "2D", else: "3D"))}
      title={dgettext("ui", "Cambiar a dados %{other}", other: if(@engine == "3d", do: "2D", else: "3D"))}>
      <i class="px px-d20" aria-hidden="true"></i>{String.upcase(@engine)}
    </button>
    <span :if={not @available} id="dice-engine-mode" class="ctl-mode">
      <i class="px px-d20" aria-hidden="true"></i>{dgettext("ui", "Dados 2D")}
    </span>
    """
  end

  attr(:roll_mode, :string, default: "auto")
  attr(:engine, :string, default: "2d")
  attr(:rolling, :boolean, default: false)

  def roll_mode_control(assigns) do
    engine = effective_engine(assigns.engine)
    available = manual_cup_available?(engine)
    mode = effective_roll_mode(assigns.roll_mode, engine)
    assigns = assign(assigns, mode: mode, available: available)

    ~H"""
    <button
      :if={@available}
      id="dice-roll-mode-toggle"
      class={"ctl-btn #{if @mode == "manual", do: "ctl-active", else: ""}"}
      phx-click="toggle_dice_roll_mode"
      disabled={@rolling}
      aria-pressed={to_string(@mode == "manual")}
      aria-label={
        if @mode == "manual",
          do: dgettext("ui", "Tirada manual con cubilete activada. Cambiar a tirada automática."),
          else: dgettext("ui", "Tirada automática activada. Cambiar a tirada manual con cubilete.")
      }
      title={
        if @mode == "manual",
          do: dgettext("ui", "Tirada manual (cubilete) — pulsa para cambiar a automática"),
          else: dgettext("ui", "Tirada automática — pulsa para tirar a mano con cubilete")
      }
    >
      <i class="px px-d20" aria-hidden="true"></i>{if @mode == "manual", do: dgettext("ui", "Cubilete"), else: dgettext("ui", "Tirada auto")}
    </button>
    """
  end

  attr(:engine, :string, default: "2d")

  def engine_picker(assigns) do
    assigns =
      assign(assigns, engine: effective_engine(assigns.engine), available: three_d_available?())

    ~H"""
    <div class="engine-toggle">
      <button type="button" class={"engine-opt #{if @engine == "2d", do: "sel", else: ""}"}
        aria-pressed={to_string(@engine == "2d")} phx-click="pick_engine" phx-value-engine="2d">
        <span class="eo-tk"><i class="px px-d20" aria-hidden="true"></i></span>
        <span class="eo-n">2D</span><span class="eo-d">{dgettext("ui", "Rápidos y ligeros")}</span>
      </button>
      <button type="button" class={"engine-opt #{if @engine == "3d", do: "sel", else: ""}"}
        aria-pressed={to_string(@engine == "3d")} phx-click="pick_engine" phx-value-engine="3d"
        disabled={not @available}>
        <span class="eo-tk"><i class="px px-orb" aria-hidden="true"></i></span>
        <span class="eo-n">3D</span><span class="eo-d">{if @available, do: dgettext("ui", "Ruedan sobre la mesa"), else: dgettext("ui", "No disponible")}</span>
      </button>
    </div>
    """
  end

  attr(:roll_mode, :string, default: "auto")
  attr(:engine, :string, default: "2d")

  def roll_mode_picker(assigns) do
    engine = effective_engine(assigns.engine)
    available = manual_cup_available?(engine)
    mode = effective_roll_mode(assigns.roll_mode, engine)
    assigns = assign(assigns, mode: mode, available: available)

    ~H"""
    <div class="engine-toggle roll-mode-toggle">
      <button type="button" id="dice-mode-auto"
        class={"engine-opt #{if @mode == "auto", do: "sel", else: ""}"}
        aria-pressed={to_string(@mode == "auto")} phx-click="pick_roll_mode" phx-value-mode="auto">
        <span class="eo-tk"><i class="px px-orb" aria-hidden="true"></i></span>
        <span class="eo-n">{dgettext("ui", "Automática")}</span>
        <span class="eo-d">{dgettext("ui", "El motor tira los dados solos")}</span>
      </button>
      <button type="button" id="dice-mode-manual"
        class={"engine-opt #{if @mode == "manual", do: "sel", else: ""}"}
        aria-pressed={to_string(@mode == "manual")} phx-click="pick_roll_mode" phx-value-mode="manual"
        disabled={not @available}>
        <span class="eo-tk"><i class="px px-d20" aria-hidden="true"></i></span>
        <span class="eo-n">{dgettext("ui", "Manual (Cubilete)")}</span>
        <span class="eo-d">{if @available, do: dgettext("ui", "Agita y lanza tus propios dados"), else: dgettext("ui", "No disponible")}</span>
      </button>
    </div>
    """
  end

  # ----------------------------------------------------------------- modal

  attr(:show, :boolean, default: false)
  attr(:mode, :string, default: "modal")
  attr(:rolling, :boolean, default: false)
  attr(:hand, :list, default: [])
  attr(:groups, :list, default: [])
  attr(:engine, :string, default: "2d")
  attr(:manual_request, :map, default: nil)

  def stage(assigns) do
    assigns =
      assigns
      |> assign(:engine, effective_engine(assigns.engine))
      |> assign(:stage_id, stage_id(effective_engine(assigns.engine)))
      |> assign(:palette, @dice_palette)
      |> assign(:manual?, not is_nil(assigns.manual_request))

    ~H"""
    <%!-- The same stage serves both modes so the dic_ex hook never remounts:
         "modal" for the viewer's own roll, "tray" (floating window, no backdrop,
         no focus capture) for everyone else's. DiceWindow adds desktop drag,
         resize and localStorage persistence. --%>
    <div
      id="dice-overlay"
      phx-hook="DiceWindow"
      class={"modal dice-overlay dice-#{@mode} #{if @manual?, do: "dice-manual-active", else: ""} #{unless @show, do: "dice-hidden"}"}
      inert={not @show}
      phx-click={if @mode == "modal" and not @manual?, do: "dismiss_dice"}
      phx-window-keydown={if @show and @mode == "modal", do: if(@manual?, do: "skip_manual_roll", else: "dismiss_dice")}
      phx-key="escape"
    >
      <.focus_wrap id="dice-dialog" class="modal-box dice-modal-box"
        role={if @mode == "modal", do: "dialog", else: "status"}
        aria-modal={to_string(@mode == "modal")} aria-labelledby="dice-dialog-title"
        aria-describedby={if @mode == "modal", do: "dice-dialog-help"}
        aria-live={if @mode == "tray", do: "polite"}
        aria-hidden={to_string(not @show)} tabindex="-1">
        <div class="dice-titlebar" data-dice-drag title={dgettext("ui", "Arrastra para mover · Doble clic para restablecer")}>
          <h2 id="dice-dialog-title">
            <i class="px px-d20" aria-hidden="true"></i>
            {if @manual?, do: dgettext("ui", "Tu tirada"), else: dgettext("ui", "Tirada")}
          </h2>
          <div class="dice-titlebar-actions">
            <button type="button" class="dice-win-btn" data-dice-reset hidden
              title={dgettext("ui", "Restablecer posición y tamaño")}
              aria-label={dgettext("ui", "Restablecer posición y tamaño")}>↺</button>
            <button :if={@show and @mode == "tray"} id="dice-tray-close" type="button" class="btn btn-sm dice-close dice-close-icon"
              phx-click="dismiss_dice" aria-label={dgettext("ui", "Cerrar tirada")}>×</button>
          </div>
        </div>

        <div :if={@manual?} id="dice-manual-banner" class="dice-manual-banner">
          <span class="dice-manual-reason">{@manual_request.reason}</span>
          <span class="dice-manual-badge">{manual_dice_notation(@manual_request)}</span>
        </div>

        <%!-- The dic_ex hook owns this element. It is always in the DOM (toggled
             via .dice-hidden) so push_event reliably reaches a mounted hook.
             The stage child is phx-update="ignore": the hook draws the dice
             canvases and LiveView must never diff them. --%>
        <div
          id={@stage_id}
          class={"dicex-roller dicex-engine-#{@engine}"}
          phx-hook={dice_hook(@engine)}
          data-palette={@palette}
        >
          <div id={"#{@stage_id}-canvas"} class="dicex-stage" data-dicex-stage phx-update="ignore"></div>
        </div>

        <div :if={@groups != [] and (not @rolling or @manual?)} class="dice-groups">
          <.group_card :for={{g, i} <- Enum.with_index(@groups)} :key={i} g={g} />
        </div>
        <div :if={not @rolling and @groups == [] and @hand != [] and not @manual?} class="dicex-result dice-results">
          <div class="dice-results-title">{dgettext("ui", "Resultados")}</div>
          <div class="dice-result-list">
            <div :for={die <- dice_entries(@hand)} :key={die.index} class="die-result">
              <span class="die-kind">{die.label}</span>
              <span class="die-value">{die.value}</span>
            </div>
          </div>
        </div>
        <div :if={@rolling and not @manual?} class="dice-rolling-wrap">
          <div class="dice-rolling-text">{dgettext("ui", "tirando…")}</div>
        </div>

        <div :if={@mode == "modal" and @manual?} class="dice-modal-foot dice-manual-foot">
          <button :if={@show} id="dice-skip-manual" type="button" class="btn btn-sm dice-skip-btn"
            phx-click="skip_manual_roll">
            {dgettext("ui", "Tirar automáticamente")}
          </button>
          <p id="dice-dialog-help" class="dice-dismiss">
            {dgettext("ui", "Mueve y baja el cubilete para lanzar · Escape para tirar auto")}
          </p>
        </div>

        <div :if={@mode == "modal" and not @manual?} class="dice-modal-foot">
          <button :if={@show} id="dice-close" type="button" class="btn btn-sm dice-close"
            phx-click="dismiss_dice"
            phx-mounted={JS.push_focus(to: ":focus") |> JS.focus(to: "#dice-close")}
            phx-remove={JS.pop_focus()}>
            {dgettext("ui", "Cerrar tirada")}
          </button>
          <p id="dice-dialog-help" class="dice-dismiss">{dgettext("ui", "Escape o toca para cerrar")}</p>
        </div>

        <div class="dice-resize dice-resize-n" data-dice-resize="n" aria-hidden="true"></div>
        <div class="dice-resize dice-resize-s" data-dice-resize="s" aria-hidden="true"></div>
        <div class="dice-resize dice-resize-e" data-dice-resize="e" aria-hidden="true"></div>
        <div class="dice-resize dice-resize-w" data-dice-resize="w" aria-hidden="true"></div>
        <div class="dice-resize dice-resize-ne" data-dice-resize="ne" aria-hidden="true"></div>
        <div class="dice-resize dice-resize-nw" data-dice-resize="nw" aria-hidden="true"></div>
        <div class="dice-resize dice-resize-sw" data-dice-resize="sw" aria-hidden="true"></div>
        <div class="dice-resize dice-resize-se" data-dice-resize="se" aria-hidden="true"></div>
      </.focus_wrap>
    </div>
    """
  end

  # One roll group as a labeled, comparison-aware card: who rolled, why, the
  # dice + modifier + total, and — for contests — the opposing side (AC/DC) with
  # the outcome colored.
  attr(:g, :map, required: true)

  def group_card(assigns) do
    assigns =
      assign(
        assigns,
        :outcome_css,
        RollFormat.outcome_css(assigns.g[:outcome] || assigns.g["outcome"])
      )

    ~H"""
    <div class={"dice-group #{@outcome_css}"}>
      <div class="dg-head">
        <span class="dg-who">{(@g[:who] || @g["who"] || "—")}</span>
        <span class="dg-reason">{(@g[:reason] || @g["reason"] || "")}</span>
      </div>
      <div class="dg-line">
        <span class="dg-dice">{RollFormat.format_dice(@g)}</span>
        <span class="dg-against">{RollFormat.format_against_spaced(@g[:against] || @g["against"])}</span>
      </div>
      <div class="dg-outcome">{RollFormat.outcome_label(@g[:outcome] || @g["outcome"])}</div>
      <div :if={RollFormat.hp_note(@g) != ""} class="dg-hp">{RollFormat.hp_note(@g)}</div>
    </div>
    """
  end
end
