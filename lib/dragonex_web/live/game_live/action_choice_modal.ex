defmodule DragonexWeb.GameLive.ActionChoiceModal do
  @moduledoc """
  Interactive weapon / spell / potion / target disambiguation modal for
  `DragonexWeb.GameLive.Show`.

  Owned per connected player LiveView: never touches `Repo` or mutates `World`,
  never burns tokens, and always submits the final declaration through the
  table's single-writer `Dragonex.Game.declare/3`.
  """

  use Phoenix.Component
  use Gettext, backend: Dragonex.Gettext

  alias Dragonex.ActionChoice

  # ------------------------------------------------------------------ state

  @doc "Refresh an open modal against the latest snapshot; close if invalid."
  def refresh(%{assigns: %{action_choice: nil}} = socket), do: socket

  def refresh(%{assigns: %{action_choice: %ActionChoice{} = choice} = assigns} = socket) do
    cond do
      assigns[:status] == :ended or assigns[:viewer] in [nil, "dm"] or assigns[:auto_play] == true ->
        assign(socket, action_choice: nil)

      true ->
        case ActionChoice.refresh(choice, assigns[:world], assigns[:viewer]) do
          {:ok, refreshed} -> assign(socket, action_choice: refreshed)
          :close -> assign(socket, action_choice: nil)
        end
    end
  end

  def refresh(socket), do: socket

  # ----------------------------------------------------------------- events

  def handle_event("action_choice_select_item", %{"id" => id}, socket) do
    case socket.assigns[:action_choice] do
      %ActionChoice{} = choice ->
        {:noreply, assign(socket, action_choice: ActionChoice.select_item(choice, id))}

      _ ->
        {:noreply, socket}
    end
  end

  def handle_event("action_choice_select_slot", %{"level" => level}, socket) do
    case socket.assigns[:action_choice] do
      %ActionChoice{} = choice ->
        {:noreply, assign(socket, action_choice: ActionChoice.select_slot(choice, level))}

      _ ->
        {:noreply, socket}
    end
  end

  def handle_event("action_choice_select_target", %{"target" => target}, socket) do
    case socket.assigns[:action_choice] do
      %ActionChoice{} = choice ->
        {:noreply, assign(socket, action_choice: ActionChoice.select_target(choice, target))}

      _ ->
        {:noreply, socket}
    end
  end

  def handle_event("action_choice_cancel", _params, socket) do
    {:noreply, assign(socket, action_choice: nil)}
  end

  def handle_event("action_choice_keydown", %{"key" => "Escape"}, socket) do
    if socket.assigns[:action_choice] do
      {:noreply, assign(socket, action_choice: nil)}
    else
      {:noreply, socket}
    end
  end

  def handle_event("action_choice_keydown", _params, socket), do: {:noreply, socket}

  def handle_event(_event, _params, socket), do: {:noreply, socket}

  def handle_event("action_choice_confirm", _params, socket, submit_fn)
      when is_function(submit_fn, 3) do
    case socket.assigns[:action_choice] do
      %ActionChoice{text: draft} = choice ->
        if ActionChoice.ready?(choice) do
          text = ActionChoice.compose(choice)
          socket = assign(socket, action_choice: nil)
          {:noreply, submit_fn.(socket, text, draft)}
        else
          {:noreply, socket}
        end

      _ ->
        {:noreply, socket}
    end
  end

  def handle_event("action_choice_send_raw", _params, socket, submit_fn)
      when is_function(submit_fn, 3) do
    case socket.assigns[:action_choice] do
      %ActionChoice{text: text} ->
        socket = assign(socket, action_choice: nil)
        {:noreply, submit_fn.(socket, text, text)}

      _ ->
        {:noreply, socket}
    end
  end

  # ------------------------------------------------------------------ modal

  attr(:choice, :any, default: nil)
  attr(:can_act, :boolean, default: false)

  def modal(assigns) do
    choice = assigns.choice

    assigns =
      if choice do
        selected = ActionChoice.selected_option(choice)
        targets = ActionChoice.current_targets(choice)
        scope = ActionChoice.current_scope(choice)
        ready? = ActionChoice.ready?(choice)
        preview = if ready?, do: ActionChoice.compose(choice), else: nil

        assign(assigns,
          selected: selected,
          targets: targets,
          scope: scope,
          ready?: ready?,
          preview: preview
        )
      else
        assign(assigns,
          selected: nil,
          targets: [],
          scope: :none,
          ready?: false,
          preview: nil
        )
      end

    ~H"""
    <div
      :if={@choice}
      id="action-choice-modal"
      class="modal action-choice-modal"
      phx-window-keydown="action_choice_keydown"
    >
      <div class="settings-backdrop" phx-click="action_choice_cancel"></div>
      <div
        class="modal-box action-choice-box win-open"
        role="dialog"
        aria-modal="true"
        aria-labelledby="action-choice-title"
      >
        <div class="ac-header">
          <h2 id="action-choice-title">
            <i class={"px px-#{title_icon(@choice.kind)}"} aria-hidden="true"></i>
            {title_text(@choice.kind)}
          </h2>
          <span :if={not @can_act} class="ac-queue-pill">
            {dgettext("ui", "Se encolará para tu turno")}
          </span>
        </div>

        <p class="ac-quote">
          «{@choice.text}»
          <span :if={@choice.kind == :target and is_binary(@choice.fixed_item_label)} class="ac-fixed-tag">
            {@choice.fixed_item_label}
          </span>
        </p>

        <div :if={@choice.needs_item? and @choice.item_options != []} class="ac-section">
          <div class="settings-label">{item_section_label(@choice.kind)}</div>
          <div class="ac-grid" role="group" aria-label={item_section_label(@choice.kind)}>
            <button
              :for={opt <- @choice.item_options}
              type="button"
              phx-click="action_choice_select_item"
              phx-value-id={opt.id}
              disabled={opt.disabled?}
              aria-pressed={to_string(@choice.selected_item == opt.id)}
              class={[
                "ac-card",
                @choice.selected_item == opt.id && "sel",
                opt.disabled? && "is-disabled"
              ]}
            >
              <div class="ac-card-head">
                <span class="ac-card-title">
                  <i class={"px px-#{opt.icon}"} aria-hidden="true"></i>
                  <span>{opt.label}</span>
                </span>
                <span :if={opt.badge || opt.concentration} class="ac-badges">
                  <span :if={opt.badge} class="ac-badge">{opt.badge}</span>
                  <span :if={opt.concentration} class="ac-badge ac-conc" title={dgettext("ui", "Concentración")}>C</span>
                </span>
              </div>
              <div :if={opt.meta not in [nil, ""]} class="ac-card-meta">{opt.meta}</div>
              <div :if={opt.reason} class="ac-card-reason">{opt.reason}</div>
              <div :if={is_nil(opt.reason) and opt.effect not in [nil, ""]} class="ac-card-effect">
                {opt.effect}
              </div>
              <div :if={opt.concentration_warning} class="ac-card-warn">
                ⚠ {opt.concentration_warning}
              </div>
            </button>
          </div>
        </div>

        <div :if={@selected && length(@selected.available_slots) > 1} class="ac-section">
          <div class="settings-label">{dgettext("ui", "Casilla de conjuro")}</div>
          <div class="ac-slots" role="group" aria-label={dgettext("ui", "Casilla de conjuro")}>
            <button
              :for={tier <- @selected.available_slots}
              type="button"
              phx-click="action_choice_select_slot"
              phx-value-level={tier}
              aria-pressed={to_string(@choice.selected_slot == tier)}
              class={["settings-pbtn", @choice.selected_slot == tier && "sel"]}
            >
              {dgettext("ui", "Nivel %{level}", level: tier)}
              <span :if={Map.get(@selected.slot_counts || %{}, tier)} class="ac-slot-rem">
                ({Map.get(@selected.slot_counts, tier)})
              </span>
            </button>
          </div>
        </div>

        <div :if={@targets != []} class="ac-section">
          <div class="settings-label">{target_section_label(@scope)}</div>
          <div class="ac-grid ac-targets" role="group" aria-label={target_section_label(@scope)}>
            <button
              :for={t <- @targets}
              type="button"
              phx-click="action_choice_select_target"
              phx-value-target={t.name}
              aria-pressed={to_string(@choice.selected_target == t.name)}
              class={[
                "ac-card ac-target-card",
                "side-#{t.kind}",
                @choice.selected_target == t.name && "sel"
              ]}
            >
              <div class="ac-card-head">
                <span class="ac-card-title">
                  <i class={"px px-#{t.icon}"} aria-hidden="true"></i>
                  <span>{t.name}</span>
                </span>
                <span class="ac-badges">
                  <span :if={t.self?} class="you-tag">{dgettext("ui", "TÚ")}</span>
                  <span :if={t.downed?} class="ac-badge ac-down">{dgettext("ui", "Caído")}</span>
                </span>
              </div>
              <div class="ac-hp-track" aria-hidden="true">
                <span class="ac-hp-fill" style={"width: #{t.hp_pct}%"}></span>
              </div>
              <div class="ac-card-meta">{t.hp_line}</div>
            </button>
          </div>
        </div>

        <p :if={@preview} class="ac-preview" aria-live="polite">
          <span class="ac-preview-arrow" aria-hidden="true">→</span>
          <span>{@preview}</span>
        </p>

        <div class="ac-actions">
          <button type="button" class="btn ac-btn-cancel" phx-click="action_choice_cancel">
            {dgettext("ui", "Cancelar")}
          </button>
          <button type="button" class="btn ac-btn-raw" phx-click="action_choice_send_raw">
            {dgettext("ui", "Enviar tal cual")}
          </button>
          <button
            type="button"
            id="action-choice-confirm"
            class="btn btn-primary ac-btn-confirm"
            phx-click="action_choice_confirm"
            disabled={not @ready?}
          >
            {if @can_act, do: dgettext("ui", "Actuar"), else: dgettext("ui", "Declarar")}
          </button>
        </div>
      </div>
    </div>
    """
  end

  defp title_icon(:weapon), do: "swords"
  defp title_icon(:spell), do: "fire"
  defp title_icon(:potion), do: "potion"
  defp title_icon(:target), do: "d20"

  defp title_text(:weapon), do: dgettext("ui", "¿Con qué arma atacas?")
  defp title_text(:spell), do: dgettext("ui", "¿Qué conjuro lanzas?")
  defp title_text(:potion), do: dgettext("ui", "¿Qué poción usas?")
  defp title_text(:target), do: dgettext("ui", "¿Sobre quién actúas?")

  defp item_section_label(:weapon), do: dgettext("ui", "Tus armas")
  defp item_section_label(:spell), do: dgettext("ui", "Tus conjuros")
  defp item_section_label(:potion), do: dgettext("ui", "Tus pociones")
  defp item_section_label(_), do: dgettext("ui", "Opciones")

  defp target_section_label(:hostile), do: dgettext("ui", "¿A quién atacas?")
  defp target_section_label(:ally), do: dgettext("ui", "¿Sobre quién?")
  defp target_section_label(_), do: dgettext("ui", "Objetivo")
end
