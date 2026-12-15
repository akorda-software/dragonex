defmodule DragonexWeb.HeroLive.LevelUp do
  @moduledoc """
  Pantalla de subida de nivel de un héroe, dentro del creador.

  Vive en la biblioteca del héroe (fuente de verdad): al confirmar, aplica el
  nivel + PG + elecciones (ASI, hechizos nuevos) al `Hero` vía
  `Accounts.level_up_hero/3`. Si el héroe está en partida, la partida se
  sincroniza desde aquí (ver `Dragonex.Games.sync_hero_level_up/3`).
  """

  use DragonexWeb, :live_view
  use Gettext, backend: Dragonex.Gettext

  require Logger

  alias Dragonex.{Accounts, Heroes.Catalog, Heroes.Progression, Heroes.Translations}

  @asi_abilities %{
    "str" => :str,
    "dex" => :dex,
    "con" => :con,
    "int" => :int,
    "wis" => :wis,
    "cha" => :cha
  }
  @asi_steps %{"-1" => -1, "1" => 1}

  @impl true
  def mount(%{"id" => id} = params, _session, socket) do
    user = socket.assigns.current_user

    with %{} = owned <- Accounts.get_user_hero(user, id) do
      {hero, game_id} = from_game(user, owned, params["game_id"])
      sheet = Accounts.hero_sheet(hero)
      return_to = if game_id, do: "/games/#{game_id}", else: "/heroes/#{hero.id}"
      socket = assign(socket, game_id: game_id, return_to: return_to)

      if sheet.level >= 20 do
        {:ok, push_navigate(socket, to: return_to)}
      else
        {:ok, mount_level_up(socket, user, hero, sheet)}
      end
    else
      _ -> {:ok, Phoenix.LiveView.redirect(socket, to: "/heroes")}
    end
  end

  # Only an authorized seat supplies a destination. A bad query behaves
  # exactly like an ordinary library visit and never echoes the supplied ID.
  defp from_game(_user, hero, nil), do: {hero, nil}

  defp from_game(user, hero, game_id) do
    case Accounts.sync_hero_game_xp(user, hero.id, game_id) do
      {:ok, result} -> result
      {:error, _} -> {hero, nil}
    end
  end

  defp mount_level_up(socket, user, hero, sheet) do
    new_level = sheet.level + 1
    bundle = Accounts.custom_bundle(user)
    max_sl = Progression.max_spell_level(sheet.class, new_level)

    spells_by_level =
      if Progression.caster?(sheet.class) and max_sl >= 1 do
        Catalog.spells_for_class_up_to(sheet.class, max_sl, Dragonex.I18n.locale(),
          custom: bundle
        )
      else
        %{}
      end

    known = MapSet.new(Enum.map(sheet.spells || [], & &1.name))

    socket
    |> assign(:current_user, user)
    |> assign(:hero, hero)
    |> assign(:sheet, sheet)
    |> assign(:bundle, bundle)
    |> assign(:new_level, new_level)
    |> assign(:asi?, Progression.asi_at?(new_level))
    |> assign(:asi_points, Progression.asi_points())
    |> assign(:asi, %{str: 0, dex: 0, con: 0, int: 0, wis: 0, cha: 0})
    |> assign(:spells, [])
    |> assign(:spells_by_level, spells_by_level)
    |> assign(:known_spells, known)
    |> assign(:max_spell_level, max_sl)
    |> assign(:asi_error, nil)
    |> assign(:error, nil)
    |> assign_asi_remaining()
  end

  defp assign_asi_remaining(socket) do
    used = socket.assigns.asi |> Map.values() |> Enum.sum()
    assign(socket, :asi_remaining, socket.assigns.asi_points - used)
  end

  # --- eventos ---

  @impl true
  def handle_event("asi_adjust", %{} = params, socket) do
    with true <- socket.assigns.asi?,
         {:ok, key} <- Map.fetch(@asi_abilities, params["ability"]),
         {:ok, delta} <- Map.fetch(@asi_steps, params["delta"]) do
      current = socket.assigns.asi[key]
      score = Map.get(socket.assigns.sheet, key)

      new_value =
        cond do
          delta < 0 and current > 0 -> current - 1
          delta > 0 and socket.assigns.asi_remaining > 0 and score + current < 20 -> current + 1
          true -> current
        end

      {:noreply,
       socket
       |> update(:asi, &Map.put(&1, key, new_value))
       |> assign(:asi_error, nil)
       |> assign_asi_remaining()}
    else
      false ->
        {:noreply,
         assign(
           socket,
           :asi_error,
           dgettext("ui", "Esta subida no incluye mejora de características.")
         )}

      :error ->
        {:noreply, assign(socket, :asi_error, asi_input_error())}
    end
  end

  def handle_event("asi_adjust", _, socket),
    do: {:noreply, assign(socket, :asi_error, asi_input_error())}

  @impl true
  def handle_event("toggle_spell", %{"key" => key}, socket) do
    spells =
      if key in socket.assigns.spells,
        do: List.delete(socket.assigns.spells, key),
        else: socket.assigns.spells ++ [key]

    {:noreply, assign(socket, :spells, spells)}
  end

  @impl true
  def handle_event("confirm", _params, socket) do
    choices = %{
      expected_level: socket.assigns.sheet.level,
      asi: socket.assigns.asi,
      spells_added: socket.assigns.spells,
      custom: socket.assigns.bundle
    }

    case confirm_level_up(socket.assigns, choices) do
      {:ok, _leveled} ->
        {:noreply, socket |> sync_games() |> push_navigate(to: socket.assigns.return_to)}

      {:error, :stale_level} ->
        {:noreply,
         socket
         |> put_flash(
           :info,
           dgettext(
             "ui",
             "Tu héroe ya ha cambiado. Revisa su ficha antes de volver a subir de nivel."
           )
         )
         |> push_navigate(to: socket.assigns.return_to)}

      {:error, reason} when is_binary(reason) ->
        {:noreply, assign(socket, :error, reason)}

      {:error, _} ->
        {:noreply,
         assign(socket, :error, dgettext("ui", "No se pudo aplicar la subida de nivel."))}
    end
  end

  defp confirm_level_up(%{current_user: user, hero: hero, game_id: nil}, choices),
    do: Accounts.level_up_hero(user, hero.id, choices)

  defp confirm_level_up(%{current_user: user, hero: hero, game_id: id}, choices) do
    # Other players may have earned more XP while this player chose spells.
    with {:ok, _} <- Accounts.sync_hero_game_xp(user, hero.id, id) do
      Accounts.level_up_hero(user, hero.id, choices)
    end
  end

  # Si el héroe está en partida, aplica los mismos deltas al Character vivo sin
  # pisar el estado transitorio (HP dañado, condiciones, slots). Lo enruta por el
  # GenServer `Game` en toda partida iniciada (single-writer), incluso si hace
  # falta rehidratar su proceso. `Games` solo escribe una sala configurándose.
  #
  # El héroe (fuente de verdad) YA subió al llegar aquí. Si la sincronización a
  # la partida falla, registramos el fallo y avisamos al volver a esa mesa.
  defp sync_games(socket) do
    %{current_user: user, hero: hero} = socket.assigns
    sheet = Accounts.hero_sheet(Accounts.get_user_hero(user, hero.id))

    Enum.reduce(Dragonex.Games.games_using_hero(hero.id), socket, fn game_id, socket ->
      case sync_game(game_id, hero.id, sheet) do
        {:ok, _} ->
          socket

        {:error, reason} ->
          Logger.warning(
            "dragonex level_up: sync a partida #{game_id} falló (héroe #{hero.id}): " <>
              inspect(reason)
          )

          if game_id == socket.assigns.game_id do
            put_flash(
              socket,
              :error,
              dgettext("ui", "Tu héroe subió de nivel, pero no se pudo actualizar esta partida.")
            )
          else
            socket
          end
      end
    end)
  end

  defp sync_game(game_id, hero_id, sheet) do
    Dragonex.Games.sync_hero_level_up(game_id, hero_id, sheet)
  catch
    kind, reason -> {:error, {kind, reason}}
  end

  # --- render ---

  @impl true
  def render(assigns) do
    ~H"""
    <div class="page page-narrow lvlup">

      <div>
        <.link navigate={@return_to} class="nav-link">
          {if @game_id, do: dgettext("ui", "← volver a la partida"), else: dgettext("ui", "← ficha del héroe")}
        </.link>
      </div>
      <header class="page-head">
        <div>
          <h1 class="page-title">{dgettext("ui", "Subir de nivel")}</h1>
          <p class="sub">{@sheet.name} · {Catalog.race_label(@sheet.race)} · {Catalog.class_label(@sheet.class)} · {dgettext("ui", "nivel %{level}", level: @sheet.level)} <span class="lvl-arrow">→ {@new_level}</span></p>
          <p :if={@game_id} class="sub" data-resource="xp">{@sheet.xp} / {Progression.xp_threshold(@new_level)} XP</p>
        </div>
      </header>

      <div class="panel win-open">
        <h2><i class="px px-potion" aria-hidden="true"></i>{dgettext("ui", "Lo que sube automáticamente")}</h2>
        <p class="auto">
          {dgettext(
            "ui",
            "Nivel %{level} · Puntos de golpe aumentados (dado medio + CON) · bonificador de competencia y huecos de conjuro recalculados.",
            level: @new_level
          )}
        </p>
        <p :if={length(Progression.features_at(@sheet.class, @new_level)) > 0} class="auto">
          {dgettext("ui", "Nuevas características: %{features}",
            features: format_features(@sheet.class, @new_level)
          )}
        </p>
      </div>

      <div :if={@asi_error} id="asi-choice-error" class="error" role="alert">{@asi_error}</div>

      <div :if={@asi?} class="panel">
        <h2><i class="px px-d20" aria-hidden="true"></i>{dgettext("ui", "Mejora de característica (ASI)")}</h2>
        <div class="asi-remaining">{dgettext("ui", "Puntos restantes:")} <strong>{@asi_remaining}</strong> / {@asi_points}</div>
        <%= for ab <- [:str, :dex, :con, :int, :wis, :cha] do %>
          <% base = Map.get(@sheet, ab)
             assigned = @asi[ab]
             new_score = base + assigned %>
          <div class="asi-row">
            <div>
              <span class="ab">{Translations.ability(ab)}</span>
              <span class="score">{base} → <strong>{new_score}</strong></span>
            </div>
            <div class="asi-controls">
              <button class="btn asi-btn" phx-click="asi_adjust" phx-value-ability={ab} phx-value-delta="-1" disabled={assigned <= 0} aria-label={dgettext("ui", "Quitar punto de %{ability}", ability: Translations.ability(ab))}>−</button>
              <span class="asi-val">{if assigned > 0, do: "+#{assigned}", else: "·"}</span>
              <button class="btn asi-btn" phx-click="asi_adjust" phx-value-ability={ab} phx-value-delta="1" disabled={@asi_remaining <= 0 or new_score >= 20} aria-label={dgettext("ui", "Añadir punto a %{ability}", ability: Translations.ability(ab))}>+</button>
            </div>
          </div>
        <% end %>
      </div>

      <div :if={map_size(@spells_by_level) > 0} class="panel">
        <h2><i class="px px-book" aria-hidden="true"></i>{dgettext("ui", "Hechizos nuevos (opcional)")}</h2>
        <p class="hint-text">{dgettext("ui", "Los atenuados ya los conoce.")}</p>
        <%= for level <- Enum.sort(Map.keys(@spells_by_level)) do %>
          <div class="spell-group">
            <div class="lvl">{if level == 0,
              do: dgettext("ui", "TRUCOS"),
              else: dgettext("ui", "NIVEL %{level}", level: level)}</div>
            <div class="spell-chips">
              <%= for entry <- @spells_by_level[level] do %>
                <% known = MapSet.member?(@known_spells, entry.key)
                   selected = entry.key in @spells %>
                <button class={"spell-chip #{if selected, do: "sel"} #{if known, do: "known"}"}
                        disabled={known}
                        title={entry.effect}
                        phx-click={if not known, do: "toggle_spell"}
                        phx-value-key={entry.key}>
                  {entry.label}
                </button>
              <% end %>
            </div>
          </div>
        <% end %>
      </div>

      <div :if={@error} class="error" role="alert">{@error}</div>

      <div class="form-actions">
        <button type="button" class="btn btn-primary" phx-click="confirm"
                phx-disable-with={dgettext("ui", "Aplicando subida…")}>{dgettext("ui", "Confirmar subida →")}</button>
        <.link navigate={@return_to} class="btn btn-ghost">{dgettext("ui", "Cancelar")}</.link>
      </div>
    </div>
    """
  end

  defp asi_input_error,
    do: dgettext("ui", "Elige una característica y usa los botones de mejora disponibles.")

  defp format_features(class, level),
    do: class |> Progression.features_at(level) |> Catalog.class_features() |> Enum.join(", ")
end
