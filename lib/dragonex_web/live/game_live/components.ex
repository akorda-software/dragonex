defmodule DragonexWeb.GameLive.Components do
  @moduledoc """
  Presentational function components for the game table: the full table layout
  (topbar, chat timeline, rails, input), the waiting room, the turn bar and the
  character cards (combat tracker + detail sheet).

  Extracted from `DragonexWeb.GameLive.Show` so the markup + its tiny view
  helpers live apart from the LiveView's event handling and state. The chat
  view-model builders live in `DragonexWeb.GameLive.Chat`, the dice overlay in
  `DragonexWeb.GameLive.Dice` and the Ajustes modal in
  `DragonexWeb.GameLive.Settings`.
  """

  use Phoenix.Component
  use Gettext, backend: Dragonex.Gettext

  alias Dragonex.{Character, ClassResources, Rest, SpellSlots, TurnBudget, World}
  alias Dragonex.Rules.Effects
  alias Dragonex.Heroes.{Catalog, Progression, Translations}
  alias DragonexWeb.GameLive.{Chat, ConditionBadge, Dice, SheetChip}

  @max_npc_sheets 2

  # ----------------------------------------------------------------- turn bar

  attr(:world, :any, default: nil)
  attr(:current, :any, default: nil)
  attr(:round, :integer, default: 1)
  attr(:status, :any, default: nil)
  attr(:viewer, :any, default: nil)
  attr(:is_creator, :boolean, default: true)

  def turn_bar(
        %{
          world: %World{phase: :combat} = w,
          current: current,
          round: round,
          status: status,
          viewer: viewer
        } = assigns
      ) do
    label =
      cond do
        status == :paused ->
          paused_label(assigns)

        current == "dm" and is_binary(w.current_combatant) ->
          dgettext("ui", "Turno de %{actor}", actor: w.current_combatant)

        true ->
          turn_label(current, status, viewer)
      end

    assigns = %{
      w: w,
      current: current,
      round: round,
      status: status,
      viewer: viewer,
      label: label
    }

    ~H"""
    <span class="round"><i class="px px-swords" aria-hidden="true"></i>{dgettext("ui", "Ronda %{round}", round: @round)}</span>
    <ol class="initiative" aria-label={dgettext("ui", "Orden de iniciativa")}>
      <li
        :for={{name, idx} <- Enum.with_index(@w.initiative_order)}
        :key={name}
        class={initiative_chip_class(@w, name, @current)}
        title={chip_title(@w.characters[name], @w)}
      >
        <% {badge, badge_kind, badge_title} = initiative_badge(@w, name, idx) %>
        <span class="ini-row">
          <span class={"ini-score#{if badge_kind == :rank, do: " is-rank", else: ""}"} title={badge_title}>{badge}</span>
          <.target_name class="ini-name" name={name} interactive={target?(@w, name, @viewer, @status)} />
        </span>
        <span :if={@w.characters[name]} class={"ini-hp #{hp_level(hp_pct(@w.characters[name]))}"} aria-hidden="true">
          <span style={"width:#{hp_pct(@w.characters[name])}%"}></span>
        </span>
      </li>
    </ol>
    <span class={"whose-turn#{if @current == @viewer and @status == :waiting and is_binary(@viewer), do: " is-mine", else: ""}"}>{@label}</span>
    """
  end

  def turn_bar(%{current: current, status: status, viewer: viewer} = assigns) do
    label =
      if status == :paused, do: paused_label(assigns), else: turn_label(current, status, viewer)

    assigns = %{current: current, status: status, viewer: viewer, label: label}

    ~H"""
    <span class="phase"><i class="px px-boot" aria-hidden="true"></i>{dgettext("ui", "Exploración")}</span>
    <span class={"whose-turn#{if @current == @viewer and @status == :waiting and is_binary(@viewer), do: " is-mine", else: ""}"}>{@label}</span>
    """
  end

  # On mobile the initiative strip is the only combat overview outside the
  # drawer: each chip carries its side, a mini HP bar and whether it is down.
  defp initiative_chip_class(world, name, current) do
    c = world.characters[name]
    acting = World.acting?(world, name, current)
    down = c != nil and c.hp <= 0
    acted = acted_in_round?(world, name, acting, down)

    [
      if(acting, do: "active"),
      if(acted, do: "has-acted"),
      c && "side-#{c.side}",
      down && "is-down"
    ]
    |> Enum.filter(& &1)
    |> Enum.join(" ")
  end

  defp initiative_badge(world, name, index) do
    case Map.get(Map.get(world, :initiative_scores, %{}), name) do
      score when is_integer(score) ->
        {Integer.to_string(score), :score, dgettext("ui", "Iniciativa %{n}", n: score)}

      _ ->
        rank = index + 1
        {"##{rank}", :rank, dgettext("ui", "Turno %{n}", n: rank)}
    end
  end

  defp acted_in_round?(%World{acted_this_round: acted}, name, false, false) do
    MapSet.member?(acted || MapSet.new(), name)
  end

  defp acted_in_round?(_, _, _, _), do: false

  defp chip_title(nil, _world), do: nil

  defp chip_title(c, world) do
    conds = Enum.map(ConditionBadge.list(c, world), & &1.label)
    Enum.join([hp_line(c) | conds], " · ")
  end

  defp target?(world, name, viewer, status) do
    viewer not in [nil, "dm", name] and status != :ended and
      World.present?(world, name) and not World.down?(world, name) and
      not World.dead?(world, name)
  end

  attr(:name, :string, required: true)
  attr(:class, :string, required: true)
  attr(:interactive, :boolean, required: true)
  attr(:down, :boolean, default: false)

  defp target_name(assigns) do
    ~H"""
    <.dynamic_tag
      tag_name={if @interactive, do: "button", else: "span"}
      {if @interactive, do: [type: "button"], else: []}
      class={[@class, @interactive && "draft-target"]}
      data-insert={if @interactive, do: @name}
      aria-label={if @interactive, do: dgettext("ui", "Añadir %{name} al borrador", name: @name)}
    >{@name}<i :if={@down} class="px px-skull" aria-label={dgettext("ui", "caído")}></i></.dynamic_tag>
    """
  end

  # Only the creator holds «Reanudar»; a pause note asking to resume must not
  # leave a guest looking for a control they do not have.
  defp paused_label(%{is_creator: false} = assigns),
    do: dgettext("ui", "%{pause} · la reanuda quien creó la partida", pause: paused_turn(assigns))

  defp paused_label(assigns), do: paused_turn(assigns)

  # «En pausa · tu turno» tells the player what resuming leads to.
  defp paused_turn(%{current: viewer, viewer: viewer}) when is_binary(viewer) and viewer != "dm",
    do: dgettext("ui", "En pausa · tu turno")

  defp paused_turn(%{current: current} = assigns) when is_binary(current) do
    case actor_name(current, Map.get(assigns, :world)) do
      nil -> dgettext("ui", "En pausa · turno del DM")
      actor -> dgettext("ui", "En pausa · turno de %{actor}", actor: actor)
    end
  end

  defp paused_turn(_), do: dgettext("ui", "En pausa")

  # The DM's participant id never reaches the table: in combat its turn
  # belongs to the acting monster or NPC; otherwise it is nil («del DM»).
  defp actor_name("dm", %World{phase: :combat, current_combatant: name}) when is_binary(name),
    do: name

  defp actor_name("dm", _world), do: nil
  defp actor_name(actor, _world), do: actor

  defp turn_label(viewer, :waiting, viewer) when is_binary(viewer),
    do: dgettext("ui", "¡Tu turno!")

  defp turn_label(viewer, :running, viewer) when is_binary(viewer),
    do: dgettext("ui", "Resolviendo tu acción")

  defp turn_label("dm", _, _), do: dgettext("ui", "Turno del DM")

  defp turn_label(other, _, _) when is_binary(other),
    do: dgettext("ui", "Esperando a %{actor}", actor: other)

  defp turn_label(_, _, _), do: ""

  # --------------------------------------------------------------- sheet card

  attr(:card, :map, default: nil)
  attr(:active, :boolean, default: false)
  attr(:mine, :boolean, default: false)
  attr(:world, :any, default: nil)
  attr(:surface, :string, default: "desktop")
  attr(:compact, :boolean, default: false)
  attr(:interactive, :boolean, default: false)
  attr(:viewer, :any, default: nil)
  attr(:status, :any, default: nil)

  def sheet(assigns) do
    ~H"""
    <%= if @card do %>
      <% card = @card
         pct = hp_pct(card)
         can_target = @interactive and @world != nil and target?(@world, card.name, @viewer, @status) %>
      <div data-character={card.name} data-hp={card.hp} class={"card side-#{card.side}#{if @compact, do: " card-compact", else: ""}#{if @active, do: " your-turn", else: ""}#{if @mine, do: " mine", else: ""}#{if card.hp <= 0, do: " is-down", else: ""}"}>
        <div class="card-head">
          <h3 class="card-name">
            <%= if can_target do %>
              <.target_name class="card-target" name={card.name} interactive={true} />
            <% else %>
              {card.name}
            <% end %>
          </h3>
          <span :if={@mine} class="you-tag">{dgettext("ui", "TÚ")}</span>
          <span :if={@active} class="acting-tag">{dgettext("ui", "actuando")}</span>
          <span :if={vital_label(card)} class="down-tag"><i class="px px-skull" aria-hidden="true"></i>{vital_label(card)}</span>
        </div>
        <p :if={not @compact} class="card-sub">{card_sub(card)}</p>
        <.hp_bar pct={pct} />
        <p class="card-stats">{hp_line(card)}</p>
        <.death_pips :if={card.side == "pc" and card.hp <= 0} card={card} />
        <.experience :if={card.side == "pc"} card={card} />
        <.condition_badges card={card} world={@world} />
        <.action_economy :if={card.side == "pc"} world={@world} name={card.name} />
        <.sheet_contents :if={@mine} card={card} world={@world} interactive={true} />
        <details
          :if={card.side == "pc" and not @mine}
          id={"sheet-details-#{@surface}-#{Base.url_encode64(card.name, padding: false)}"}
          class="sheet-details"
          phx-mounted={Phoenix.LiveView.JS.ignore_attributes("open")}
        >
          <summary>
            <i class="px px-book" aria-hidden="true"></i>
            <span>{dgettext("ui", "Ficha completa")}<span class="sr-only"> · {card.name}</span></span>
          </summary>
          <.sheet_contents card={card} world={@world} interactive={false} />
        </details>
      </div>
    <% else %>
      <div class="empty-sheet"><span>{dgettext("ui", "Silla vacía")}</span></div>
    <% end %>
    """
  end

  # ----------------------------------------------------------- combat tracker

  # A scrollable initiative tracker shown in the left rail during combat: every
  # combatant in turn order with its initiative score, round status, HP bar,
  # AC, conditions and a clear marker on whoever is acting right now.
  attr(:world, :any, required: true)
  attr(:current, :any, default: nil)
  attr(:round, :integer, default: 1)
  attr(:viewer, :any, default: nil)
  attr(:status, :any, default: nil)

  def combat_tracker(assigns) do
    counts = combat_counts(assigns.world)
    assigns = assign(assigns, :counts, counts)

    ~H"""
    <div class="combat-tracker">
      <div class="ct-header">
        <i class="px px-swords" aria-hidden="true"></i> {dgettext("ui", "Iniciativa")} <span class="ct-round">{dgettext("ui", "Ronda %{round}", round: @round)}</span>
      </div>
      <div class="ct-summary" aria-label={dgettext("ui", "Resumen del combate")}>
        <span class="ct-count ct-count-allies">
          <i class="ct-dot" aria-hidden="true"></i>
          {dngettext("ui", "%{count} aliado", "%{count} aliados", @counts.allies)}
        </span>
        <span class="ct-count ct-count-enemies">
          <i class="ct-dot" aria-hidden="true"></i>
          {dngettext("ui", "%{count} enemigo", "%{count} enemigos", @counts.enemies)}
        </span>
      </div>
      <div class="ct-list">
        <div :for={{name, idx} <- Enum.with_index(@world.initiative_order)} :key={name}>
          <.combatant world={@world} name={name} index={idx} current={@current} viewer={@viewer} status={@status} />
        </div>
      </div>
    </div>
    """
  end

  defp combat_counts(%World{initiative_order: order, characters: chars}) do
    Enum.reduce(order || [], %{allies: 0, enemies: 0}, fn name, acc ->
      case Map.get(chars, name) do
        %Character{side: "enemy", hp: hp} when is_integer(hp) and hp > 0 ->
          %{acc | enemies: acc.enemies + 1}

        %Character{side: "pc", hp: hp} when is_integer(hp) and hp > 0 ->
          %{acc | allies: acc.allies + 1}

        _ ->
          acc
      end
    end)
  end

  attr(:world, :any, required: true)
  attr(:name, :string, required: true)
  attr(:index, :integer, default: 0)
  attr(:current, :any, default: nil)
  attr(:viewer, :any, default: nil)
  attr(:status, :any, default: nil)

  def combatant(assigns) do
    c = Map.get(assigns.world.characters, assigns.name)
    acting = World.acting?(assigns.world, assigns.name, assigns.current)
    down = c != nil and c.hp <= 0
    acted = acted_in_round?(assigns.world, assigns.name, acting, down)
    pct = if c, do: hp_pct(c), else: 0

    {badge, badge_kind, badge_title} =
      initiative_badge(assigns.world, assigns.name, assigns.index)

    assigns =
      assign(assigns,
        c: c,
        acting: acting,
        acted: acted,
        pct: pct,
        down: down,
        badge: badge,
        badge_kind: badge_kind,
        badge_title: badge_title
      )

    ~H"""
    <div
      data-combatant={@name}
      data-hp={@c && @c.hp}
      data-initiative={@badge}
      class={"combatant side-#{(@c && @c.side) || "pc"}#{if @acting, do: " acting", else: ""}#{if @acted, do: " has-acted", else: ""}#{if @down, do: " is-down", else: ""}#{if @name == @viewer, do: " mine", else: ""}"}
    >
      <span
        class={"ct-init#{if @badge_kind == :rank, do: " is-rank", else: ""}"}
        title={@badge_title}
        aria-label={@badge_title}
      >
        {@badge}
      </span>
      <div class="ct-body">
        <div class="ct-name">
          <.target_name class="ct-target" name={@name} interactive={target?(@world, @name, @viewer, @status)} />
          <span :if={@name == @viewer} class="you-tag">{dgettext("ui", "TÚ")}</span>
          <i :if={@acting} class="px px-arrow ct-acting-arrow" aria-label={dgettext("ui", "actuando")}></i>
          <span :if={@acted} class="ct-acted" title={dgettext("ui", "Ya actuó esta ronda")} aria-label={dgettext("ui", "ya actuó")}>✓</span>
          <i :if={@down} class="px px-skull ct-down" aria-label={dgettext("ui", "caído")}></i>
        </div>
        <.hp_bar pct={@pct} />
        <div class="ct-stats">{if @c, do: hp_line(@c), else: dgettext("ui", "HP 0/0 · CA ?")}</div>
        <.death_pips :if={@down and @c.side == "pc"} card={@c} />
        <.condition_badges card={@c} world={@world} />
      </div>
    </div>
    """
  end

  # The viewer's own sheet is always expanded, including in the mobile drawer.
  attr(:card, :map, default: nil)
  attr(:world, :any, default: nil)
  attr(:game_id, :integer, default: nil)
  attr(:player, :map, default: nil)
  attr(:interactive, :boolean, default: true)

  def detail_sheet(assigns) do
    ~H"""
    <%= if @card do %>
      <% card = @card
         pct = hp_pct(card) %>
      <div class="sheet">
        <div data-character={card.name} data-hp={card.hp} class={"card mine detail side-#{card.side}"}>
          <div class="card-head">
            <h3 class="card-name">{card.name}</h3>
            <span class="you-tag">{dgettext("ui", "TÚ")}</span>
          </div>
          <p :if={vital_label(card)} class="card-vital">{vital_label(card)}</p>
          <.hp_bar pct={pct} />
          <p class="card-stats">{hp_line(card)}</p>
          <.action_economy world={@world} name={card.name} />
          <p class="card-sub">{card_sub(card)}</p>
          <.experience :if={card.side == "pc"} card={card} player={@player} game_id={@game_id} />
          <.condition_badges card={card} world={@world} />
          <p :if={vital_label(card) == dgettext("ui", "Caído")} class="death-save-state">
            {death_saves_line(card)}
          </p>
          <.sheet_contents card={card} world={@world} interactive={@interactive} />
        </div>
      </div>
    <% end %>
    """
  end

  # Companions and the DM inspect the same live entries without draft buttons.
  defp sheet_contents(assigns) do
    ~H"""
    <.sheet_resources card={@card} world={@world} interactive={@interactive} />
    <div class="abil-grid">
      <div :for={ab <- [:str, :dex, :con, :int, :wis, :cha]} class="abil">
        <span>{Translations.ability_short(ab)}</span>
        <strong>{Map.get(@card, ab)}</strong>
      </div>
    </div>
    <div :if={@card.weapons not in [nil, []]} class="card-list sheet-weapons">
      <span>{dgettext("ui", "Armas")}</span>
      <div class="sheet-chips">
        <SheetChip.chip :for={weapon <- @card.weapons} info={SheetChip.weapon(weapon)} interactive={@interactive} />
      </div>
    </div>
    <div :if={@card.spells not in [nil, []]} class="card-list sheet-spells">
      <span>{dgettext("ui", "Hechizos")}</span>
      <div class="sheet-chips">
        <SheetChip.chip :for={spell <- @card.spells} info={SheetChip.spell(spell, @card, @world)} interactive={@interactive} />
      </div>
    </div>
    <p :if={is_map(@card.wild_shape) and @card.spells not in [nil, []]} class="card-list">{dgettext("ui", "Vuelve a tu forma original para lanzar conjuros.")}</p>
    <p :if={@card.class_features not in [nil, []]} class="card-list class-features">
      <span>{dgettext("ui", "Características de clase")}</span>{Enum.join(Catalog.class_features(@card.class_features), ", ")}
    </p>
    <.sheet_inventory card={@card} interactive={@interactive} />
    """
  end

  attr(:card, :map, required: true)
  attr(:game_id, :integer, default: nil)
  attr(:player, :map, default: nil)

  defp experience(assigns) do
    assigns =
      assign(assigns,
        xp: assigns.card.xp || 0,
        threshold: Progression.xp_threshold(assigns.card.level + 1),
        action: level_up_label(assigns.card, assigns.player)
      )

    ~H"""
    <div class="sheet-xp" data-resource="xp" aria-live="polite">
      <%= if @threshold do %>
        <div class="xp-track">
          <span>{@xp} / {@threshold} XP</span>
          <progress value={min(@xp, @threshold)} max={@threshold} aria-label={dgettext("ui", "Experiencia")}></progress>
        </div>
      <% else %>
        <span>{@xp} XP · {dgettext("ui", "Nivel máximo")}</span>
      <% end %>
      <%= if @action do %>
        <%= if @player.hero_id do %>
          <.link class="btn btn-primary btn-sm level-up"
                 navigate={"/heroes/#{@player.hero_id}/level-up?game_id=#{@game_id}"}>{@action}</.link>
        <% else %>
          <button type="button" class="btn btn-primary btn-sm level-up"
                  phx-click="level_up_preset" phx-value-level={@card.level}
                  phx-disable-with={dgettext("ui", "Aplicando subida…")}>{@action}</button>
        <% end %>
      <% end %>
    </div>
    """
  end

  defp level_up_label(%{name: name, level: level, xp: xp}, %{name: name}) do
    if Progression.can_level_up?(level, xp || 0),
      do: dgettext("ui", "Subir a nivel %{level}", level: level + 1)
  end

  defp level_up_label(_, _), do: nil

  attr(:card, :map, required: true)
  attr(:interactive, :boolean, default: false)

  def sheet_inventory(assigns) do
    ~H"""
    <section class="sheet-inventory" aria-label={dgettext("ui", "Inventario de %{name}", name: @card.name)}>
      <p class="card-list"><span>{dgettext("ui", "Inventario")}</span></p>
      <ul :if={(@card.inventory || []) != []} class="inventory-list" tabindex="0" aria-label={dgettext("ui", "Objetos de %{name}", name: @card.name)}>
        <li :for={item <- @card.inventory} data-item={item.name} data-qty={item.qty}>
          <SheetChip.chip info={SheetChip.item(item)} interactive={@interactive} />
          <span class="inventory-quantity">×{item.qty}</span>
        </li>
      </ul>
      <p :if={(@card.inventory || []) == []} class="inventory-empty">{dgettext("ui", "Sin objetos registrados.")}</p>
    </section>
    """
  end

  attr(:card, :map, required: true)
  attr(:world, :any, default: nil)
  attr(:interactive, :boolean, default: false)

  def sheet_resources(assigns) do
    live =
      if match?(%World{}, assigns.world), do: World.character(assigns.world, assigns.card.name)

    assigns =
      assign(assigns,
        live: live,
        slots: live && spell_reserves(assigns.world, live),
        hit_dice: live && Rest.remaining(assigns.world, live.name),
        abilities: live && abilities(live),
        original_hit_points: live && original_hit_points(live.wild_shape)
      )

    ~H"""
    <dl :if={@live} class="sheet-resources">
      <div :if={is_map(@live.wild_shape)} data-resource="native-hit-points">
        <dt>{dgettext("ui", "Forma original")}</dt>
        <dd class={if @original_hit_points == dgettext("ui", "Sin registrar"), do: "resource-note", else: ""}>{@original_hit_points}</dd>
      </div>
      <div data-resource="hit-dice">
        <dt>{dgettext("ui", "Dados de golpe")}</dt>
        <dd class={if @hit_dice == 0, do: "resource-spent", else: ""}>{@hit_dice}/{@live.level} · d{World.hit_die_size(@live.class)}</dd>
      </div>
      <div :if={@slots != []} class="spell-reserve-label">
        <dt>{if SpellSlots.pact_caster?(@live.class), do: dgettext("ui", "Casillas de pacto"), else: dgettext("ui", "Casillas de conjuro")}</dt>
        <dd :if={@slots == nil} class="resource-note">{dgettext("ui", "Casillas sin registro")}</dd>
      </div>
      <div :for={{level, count, capacity} <- @slots || []} :key={level} data-resource={"spell-slot-#{level}"}>
        <dt>{dgettext("ui", "Nivel %{level}", level: level)}</dt>
        <dd class={if count == 0, do: "resource-spent", else: ""}>{slot_line(count, capacity)}</dd>
      </div>
      <div :for={{id, info} <- @abilities} :key={id} data-resource={id} class="sheet-ability">
        <dt><SheetChip.chip info={info} interactive={@interactive} /></dt>
        <dd class={if info.reason, do: "resource-spent", else: ""}>{info.state}</dd>
      </div>
    </dl>
    """
  end

  defp abilities(card) do
    uses =
      for {id, label, spent} <- limited_uses(card) do
        state = if spent, do: dgettext("ui", "Gastado"), else: dgettext("ui", "Disponible")
        {id, SheetChip.ability(id, label, state, spent, card.level)}
      end

    pools =
      for pool <- resource_pools(card) do
        state = reserve_line(pool.remaining, pool.capacity)

        {pool.field,
         SheetChip.ability(pool.field, pool.label, state, pool.remaining == 0, card.level)}
      end

    uses ++ pools
  end

  # Actions and World gate these uses by class, level and race. Presets can
  # have the mechanical ability without a matching entry in class_features.
  defp limited_uses(card) do
    class =
      case card.class do
        "fighter" ->
          [
            {1, "second-wind", dgettext("ui", "Segundo aliento"), card.second_wind_used},
            {2, "action-surge", Translations.feature(:action_surge), card.action_surge_used},
            {9, "indomitable", dgettext("ui", "Indomable"), card.indomitable_used}
          ]

        "cleric" ->
          [
            {2, "channel-divinity", Translations.feature(:channel_divinity),
             card.channel_divinity_used}
          ]

        "wizard" ->
          [
            {1, "arcane-recovery", Translations.feature(:arcane_recovery),
             card.arcane_recovery_used}
          ]

        _ ->
          []
      end

    race =
      cond do
        String.downcase(card.race || "") == "dragonborn" ->
          [{1, "breath-weapon", dgettext("ui", "Aliento de dragón"), card.breath_weapon_used}]

        card.race == "half-orc" ->
          [
            {1, "relentless-endurance", Translations.trait(:relentless_endurance),
             card.relentless_endurance_used}
          ]

        true ->
          []
      end

    for {minimum, id, label, spent} <- class ++ race,
        card.level >= minimum,
        do: {id, label, spent}
  end

  # Rage counts uses already spent. The other pools store remaining uses.
  defp resource_pools(%{class: "barbarian"} = card) do
    capacity = Progression.rage_count(card.level)
    remaining = max(0, capacity - (card.rage_uses_used || 0))
    label = if card.raging, do: dgettext("ui", "Furia activa"), else: dgettext("ui", "Furia")
    [%{field: :rage, label: label, capacity: capacity, remaining: remaining}]
  end

  defp resource_pools(card), do: ClassResources.pools(card)

  # World.has_slot?/3 treats a missing tier in a tracked pool as spent.
  # A completely untracked caster instead has an unknown reserve.
  defp spell_reserves(world, card) do
    capacity = SpellSlots.for_class(card.class, card.level)

    case world.spell_slots[card.name] do
      nil ->
        if capacity == %{}, do: [], else: nil

      slots ->
        levels = Map.keys(Map.merge(capacity, slots)) |> Enum.sort()
        for level <- levels, do: {level, Map.get(slots, level, 0), capacity[level]}
    end
  end

  defp reserve_line(count, capacity),
    do:
      dgettext("ui", "%{remaining}/%{capacity} disponibles", remaining: count, capacity: capacity)

  # Sorcery points can fund slots beyond the table capacity.
  defp slot_line(count, capacity) when is_integer(capacity) and count <= capacity,
    do: reserve_line(count, capacity)

  defp slot_line(count, _capacity),
    do: dngettext("ui", "%{count} disponible", "%{count} disponibles", count)

  defp original_hit_points(%{orig_hp: hp, orig_max_hp: max_hp})
       when is_integer(hp) and hp >= 0 and is_integer(max_hp) and max_hp > 0,
       do: dgettext("ui", "%{hp}/%{max_hp} PG", hp: hp, max_hp: max_hp)

  defp original_hit_points(_), do: dgettext("ui", "Sin registrar")

  # ----------------------------------------------- shared condition formatter

  defp condition_badges(assigns) do
    assigns = assign(assigns, :badges, ConditionBadge.list(assigns.card, assigns.world))

    ~H"""
    <div :if={@badges != []} class="conds">
      <span
        :for={badge <- @badges}
        class="cond-badge" tabindex="0" role="group"
        aria-label={badge.label} data-condition={badge.key} data-concentration={badge.spell}
        data-meta={badge.meta} data-effect={badge.effect} data-state={badge.state}
      >{badge.label}</span>
    </div>
    """
  end

  defp hp_line(card) do
    temp = card.temp_hp || 0
    temp_bit = if temp > 0, do: dgettext("ui", " +%{amount} temp", amount: temp), else: ""
    ac = if is_integer(card.ac), do: Effects.effective_ac(card), else: "?"

    dgettext("ui", "HP %{hp}/%{max_hp}%{temp} · CA %{ac}",
      hp: card.hp,
      max_hp: card.max_hp,
      temp: temp_bit,
      ac: ac
    )
  end

  attr(:world, :any, required: true)
  attr(:interactive, :boolean, default: false)

  # A confirmed fact or an arrival can precede the DM's first scene description.
  def scene_strip(%{world: %World{} = w} = assigns) do
    scene = String.trim(w.scene || "")
    scene = if scene not in ["", %World{}.scene], do: scene

    others =
      for {name, c} <- Enum.sort(World.present_characters(w)),
          c.side != "pc",
          do: {name, c.side, c.hp <= 0}

    absent = w.absent_characters |> Map.keys() |> Enum.sort()

    assigns =
      assign(assigns,
        scene: scene,
        others: others,
        absent: absent,
        facts: Enum.reverse(w.facts),
        clock: elapsed_label(w.elapsed_seconds || 0),
        show: scene != nil or others != [] or absent != [] or w.facts != []
      )

    ~H"""
    <details :if={@show} id="scene-strip" class="scene-strip" phx-mounted={Phoenix.LiveView.JS.ignore_attributes("open")}>
      <summary>
        <i class="px px-torch" aria-hidden="true"></i>
        <span class="scene-lead">{@scene || dgettext("ui", "Diario de aventura")}</span>
        <span :if={@facts != []} class="scene-count">
          <i class="px px-scroll" aria-hidden="true"></i>
          {dngettext("ui", "%{count} pista", "%{count} pistas", length(@facts))}
        </span>
        <span class="scene-clock" title={dgettext("ui", "Tiempo transcurrido en la partida")}>{@clock}</span>
      </summary>
      <div class="scene-body" role="region" aria-label={dgettext("ui", "Diario de aventura")} tabindex="0">
        <p :if={@scene} class="scene-full">{@scene}</p>
        <div :if={@others != []} class="scene-present">
          <span>{dgettext("ui", "En escena")}</span>
          <.target_name
            :for={{name, side, down} <- @others}
            class={"scene-who side-#{side}#{if down, do: " is-down", else: ""}"}
            name={name} down={down} interactive={@interactive}
          />
        </div>
        <p :if={@absent != []} class="scene-absent">
          <span>{dgettext("ui", "Fuera de escena")}</span> {Enum.join(@absent, ", ")}
        </p>
        <section :if={@facts != []} class="scene-journal">
          <h3><i class="px px-scroll" aria-hidden="true"></i>{dgettext("ui", "Diario de pistas")}</h3>
          <ul class="scene-facts" aria-live="polite">
            <li :for={fact <- @facts} :key={fact}>{fact}</li>
          </ul>
        </section>
      </div>
    </details>
    """
  end

  def scene_strip(assigns), do: ~H""

  defp elapsed_label(seconds) when seconds < 60, do: dgettext("ui", "%{s} s", s: seconds)

  defp elapsed_label(seconds) when seconds < 3600,
    do: dgettext("ui", "%{m} min", m: div(seconds, 60))

  defp elapsed_label(seconds) when seconds < 86_400,
    do: dgettext("ui", "%{h} h %{m} min", h: div(seconds, 3600), m: div(rem(seconds, 3600), 60))

  defp elapsed_label(seconds),
    do:
      dgettext("ui", "%{d} d %{h} h", d: div(seconds, 86_400), h: div(rem(seconds, 86_400), 3600))

  defp quick_actions(assigns) do
    assigns = assign(assigns, :actions, quick_options(assigns.world, assigns.viewer))

    ~H"""
    <div id="quick-actions" role="group" aria-label={dgettext("ui", "Acciones rápidas")}>
      <SheetChip.chip :for={action <- @actions} interactive={true} info={action} />
    </div>
    """
  end

  defp quick_options(%World{phase: :combat} = world, viewer) do
    dodge = %SheetChip{
      label: dgettext("ui", "Esquivar"),
      icon: "shield",
      meta: dgettext("ui", "Acción"),
      effect: ConditionBadge.effect("dodging"),
      phrase: dgettext("ui", "Esquivo los ataques")
    }

    # Keep one rescue shortcut, prioritizing the ally closest to a third failure.
    fallen =
      world
      |> World.present_characters()
      |> Map.values()
      |> Enum.filter(
        &(&1.side == "pc" and &1.name != viewer and &1.hp == 0 and
            World.validate_stabilization(world, &1.name) == :ok)
      )
      |> Enum.min_by(&{-save_count(&1, :fails), &1.name}, fn -> nil end)

    if fallen do
      [
        dodge,
        %SheetChip{
          label: dgettext("ui", "Estabilizar a %{name}", name: fallen.name),
          icon: "heart",
          meta: dgettext("ui", "Acción · Medicina CD 10"),
          effect:
            dgettext(
              "ui",
              "Si tienes éxito, el aliado deja de tirar salvaciones de muerte y sigue a 0 PG."
            ),
          phrase: dgettext("ui", "Intento estabilizar a %{name}", name: fallen.name)
        }
      ]
    else
      [dodge]
    end
  end

  defp quick_options(_, _) do
    [
      %SheetChip{
        label: dgettext("ui", "Descanso corto"),
        icon: "torch",
        meta: dgettext("ui", "1 hora"),
        effect:
          dgettext(
            "ui",
            "Puedes gastar dados de golpe para curarte y recuperas habilidades de descanso corto."
          ),
        phrase: dgettext("ui", "Hacemos un descanso corto")
      },
      %SheetChip{
        label: dgettext("ui", "Descanso largo"),
        icon: "heart",
        meta: dgettext("ui", "8 horas"),
        effect:
          dgettext(
            "ui",
            "Recuperas todos los PG y casillas de conjuro y la mitad de tus dados de golpe, al menos uno."
          ),
        phrase: dgettext("ui", "Hacemos un descanso largo")
      }
    ]
  end

  attr(:world, :any, required: true)
  attr(:name, :string, required: true)

  # Combat only: which of action, bonus action and reaction are still there,
  # straight from the engine's budget (TurnBudget), so nobody has to remember.
  def action_economy(assigns) do
    budget = if is_binary(assigns.name), do: TurnBudget.remaining(assigns.world, assigns.name)

    slots =
      if budget,
        do: [
          {dgettext("ui", "Acción"), budget.action},
          {dgettext("ui", "Adicional"), budget.bonus},
          {dgettext("ui", "Reacción"), budget.reaction}
        ],
        else: []

    assigns = assign(assigns, slots: slots)

    ~H"""
    <p :if={@slots != []} class="action-economy">
      <span :for={{label, ready} <- @slots} class={"econ #{if ready, do: "is-ready", else: "is-spent"}"}>
        {label}<span class="sr-only">{if ready, do: dgettext("ui", ": disponible"), else: dgettext("ui", ": gastada")}</span>
      </span>
    </p>
    """
  end

  attr(:card, :map, required: true)

  # Three successes stabilise, three failures kill: a downed PC's saves read at
  # a glance from the tracker and the companion cards, not only their own sheet.
  def death_pips(assigns) do
    assigns =
      assign(assigns,
        successes: save_count(assigns.card, :successes),
        fails: save_count(assigns.card, :fails),
        label: death_saves_line(assigns.card)
      )

    ~H"""
    <p class="death-pips" title={@label}>
      <span class="sr-only">{@label}</span>
      <span class="pips pips-ok" aria-hidden="true"><i :for={i <- 1..3} class={if i <= @successes, do: "on"}></i></span>
      <span class="pips pips-fail" aria-hidden="true"><i :for={i <- 1..3} class={if i <= @fails, do: "on"}></i></span>
    </p>
    """
  end

  defp death_saves_line(card) do
    successes = save_count(card, :successes)
    fails = save_count(card, :fails)

    dgettext("ui", "Salvaciones de muerte: %{successes} · %{failures}",
      successes: dngettext("ui", "%{count} éxito", "%{count} éxitos", successes),
      failures: dngettext("ui", "%{count} fallo", "%{count} fallos", fails)
    )
  end

  defp vital_label(%{death_saves: %{fails: fails}}) when fails >= 3, do: dgettext("ui", "Muerto")

  defp vital_label(%{hp: hp, death_saves: %{successes: successes}})
       when is_integer(hp) and hp <= 0 and successes >= 3,
       do: dgettext("ui", "Estable")

  defp vital_label(%{hp: hp}) when is_integer(hp) and hp <= 0, do: dgettext("ui", "Caído")
  defp vital_label(_), do: nil
  defp save_count(card, kind), do: Map.get(card.death_saves || %{}, kind, 0)

  defp hp_pct(%{max_hp: max, hp: hp}) when is_integer(max) and max > 0,
    do: max(0, hp) / max * 100

  defp hp_pct(_), do: 0

  # Segmented pixel HP bar; the fill turns amber then red as it drains.
  attr(:pct, :any, required: true)

  defp hp_bar(assigns) do
    ~H"""
    <div class={"hp #{hp_level(@pct)}"} role="meter" aria-label={dgettext("ui", "Puntos de golpe")} aria-valuemin="0" aria-valuemax="100" aria-valuenow={round(@pct)}>
      <div class="hp-fill" style={"width:#{@pct}%"}></div>
    </div>
    """
  end

  defp hp_level(pct) when pct > 50, do: "hp-high"
  defp hp_level(pct) when pct > 25, do: "hp-mid"
  defp hp_level(_), do: "hp-low"

  defp card_sub(%{side: "pc"} = card) do
    identity = String.trim("#{Catalog.race_label(card.race)} #{Catalog.class_label(card.class)}")
    level = dgettext("ui", "nivel %{level}", level: card.level)
    if identity == "", do: "#{side_label(card.side)} · #{level}", else: "#{identity} · #{level}"
  end

  defp card_sub(card), do: side_label(card.side)

  defp side_label("pc"), do: dgettext("ui", "Aventurero")
  defp side_label("enemy"), do: dgettext("ui", "Enemigo")
  defp side_label("ally"), do: dgettext("ui", "Aliado")
  defp side_label(nil), do: ""
  defp side_label(other), do: String.capitalize(to_string(other))

  # ------------------------------------------------------------- full table

  attr(:entry, :map, required: true)

  defp chat_entry(assigns) do
    assigns =
      assign(assigns,
        declaration: assigns.entry.declaration,
        msg_class:
          "msg msg-#{assigns.entry.role}#{if assigns.entry.outcome, do: " roll-#{assigns.entry.outcome}", else: ""}"
      )

    ~H"""
    <div :if={@declaration} id={"event-#{@entry.seq}"} data-log-entry class={@msg_class}>
      <details class="player-declaration">
        <summary class="player-declared-chip">
          <i class="px px-quill" aria-hidden="true"></i><span class="pd-text">{dgettext("ui", "%{actor} declara", actor: @entry.actor)}</span>
        </summary>
        <p class="player-declaration-text">{@entry.text}</p>
      </details>
    </div>
    <p
      :if={not @declaration}
      id={"event-#{@entry.seq}"}
      data-log-entry
      data-event-kind={@entry.kind}
      class={@msg_class}
    >
      <span :if={@entry.who != ""}><span class="who">{@entry.who}</span>{" "}</span>{@entry.text}<span
        :if={Map.get(@entry, :consequence, "") != ""}
        class="roll-hp"
      >{Map.get(@entry, :consequence)}</span>
    </p>
    """
  end

  # The full table, rendered once the viewer has claimed a seat.
  def table(assigns) do
    assigns = assign(assigns, :sheets, sheets(assigns.world, assigns.viewer))

    ~H"""
    <% combat = match?(%World{phase: :combat}, @world) %>
    <% party_label = if @viewer in [nil, "dm"], do: dgettext("ui", "Grupo"), else: dgettext("ui", "Compañeros") %>
    <% can_act = @viewer != "dm" and @my_turn and @status == :waiting and not @busy %>
    <% can_insert = @viewer not in [nil, "dm"] and @status != :ended %>
    <% pc_names = if @world, do: for({name, %{side: "pc"}} <- @world.characters, do: name), else: [] %>
    <% character_names = if @world, do: Map.keys(@world.characters), else: [] %>
    <% shown_live = Chat.live_shown(@live_text, @live_actor, pc_names, character_names) %>

    <header class="game-topbar">
      <div class="turn-bar">
        <.turn_bar world={@world} current={@current} round={@round} status={@status} viewer={@viewer} is_creator={@is_creator == true} />
        <span id="turn-controls" class="controls" phx-hook="TurnControls">
          <span class="viewer-tag" title={dgettext("ui", "Estás jugando como")}>
            <i class={"px #{if @viewer == "dm", do: "px-eye", else: "px-shield"}"} aria-hidden="true"></i>{if @viewer == "dm", do: dgettext("ui", "Vista del DM"), else: @viewer}
          </span>
          <button :if={@is_creator and @status in [:running, :waiting]} class="ctl-btn" phx-click="pause">{dgettext("ui", "Pausa")}</button>
          <button
            :if={@viewer != "dm"}
            class={"ctl-btn #{if @auto_play, do: "ctl-active", else: ""}"}
            phx-click="toggle_auto"
            aria-pressed={to_string(@auto_play)}
            title={dgettext("ui", "La IA juega tu personaje")}
          >
            <i class="px px-orb" aria-hidden="true"></i>{if @auto_play, do: dgettext("ui", "Auto: sí"), else: dgettext("ui", "Auto")}
          </button>
          <Dice.engine_control engine={@dice_engine} rolling={@dice_rolling} />
          <Dice.roll_mode_control
            :if={@viewer != "dm"}
            roll_mode={@dice_roll_mode}
            engine={@dice_engine}
            rolling={@dice_rolling}
          />
          <.link :if={@is_creator and @viewer != "dm"} patch={"/games/#{@game_id}?as=dm"} class="ctl-btn" title={dgettext("ui", "Ver la partida como el DM")}>
            <i class="px px-eye" aria-hidden="true"></i>DM
          </.link>
          <.link :if={@is_creator and @viewer == "dm"} patch={"/games/#{@game_id}"} class="ctl-btn">
            <i class="px px-shield" aria-hidden="true"></i>{dgettext("ui", "Mi personaje")}
          </.link>
          <button class="ctl-btn" phx-click="share" title={dgettext("ui", "Copiar el enlace de la partida")}>
            <i class="px px-key" aria-hidden="true"></i>{dgettext("ui", "Invitar")}
          </button>
          <button :if={@is_creator} class="ctl-btn ai-btn" phx-click="open_settings" aria-label={dgettext("ui", "Ajustes de IA")} title={dgettext("ui", "Ajustes de IA: %{model}", model: @ai_label)}>
            <i class="px px-gear ai-gear" aria-hidden="true"></i>
            <span class="ai-label">{@ai_label}</span>
          </button>
          <.link navigate="/" class="ctl-btn ctl-exit" title={dgettext("ui", "Volver a tus partidas")}>{dgettext("ui", "Salir")}</.link>
        </span>
      </div>
    </header>

    <div id="game-table" phx-hook="PlayerSheets" class={"game-body#{if @sheet_open, do: " sheet-open", else: ""}"}>
    <aside class="game-rail game-rail-left">
      <%= if combat do %>
        <.combat_tracker world={@world} current={@current} round={@round} viewer={@viewer} status={@status} />
      <% else %>
        <.detail_sheet :if={@sheets.own} card={@sheets.own} world={@world} player={@viewer_character} game_id={@game_id} interactive={can_insert} />
        <div :for={card <- @sheets.left} :key={card.name} class="sheet">
          <.sheet world={@world} card={card} active={active_card?(@world, card, @current)} compact={card.side == "enemy"} interactive={can_insert} viewer={@viewer} status={@status} />
        </div>
      <% end %>
    </aside>

    <section class="game-center">
      <.scene_strip world={@world} interactive={can_insert} />
      <div class="game-log" id="log" phx-hook="AutoScroll">
        <p :if={@history_limited} class="msg msg-system history-limit">
          {dgettext("ui", "Has alcanzado el límite del historial visible. La crónica completa sigue guardada.")}
        </p>
        <button
          :if={@has_more_events}
          class="load-more-btn"
          phx-click="load_more_log"
          title={dgettext("ui", "Cargar turnos anteriores")}
        >
          {dgettext("ui", "↑ cargar turnos anteriores")}
        </button>

        <div :for={{block, bi} <- Enum.with_index(@chat)} :key={block.header && block.header.turn_id || bi} class="turn-block">
          <div :if={block.header} class="turn-head">
            <span class="th-line">
              <span class={"th-actor #{Chat.th_actor_class(block.header.actor, @viewer, @auto_play)}"}>
                {Chat.header_label(block.header, @viewer, @auto_play)}
              </span>
              <span :if={block.header.phase == "combat"} class="th-phase">{dgettext("ui", "combate")}</span>
            </span>
          </div>

          <.chat_entry
            :for={entry <- block.events}
            :key={entry.seq}
            entry={entry}
          />
        </div>
        <p :if={@busy and shown_live == ""} class="msg msg-system thinking" role="status" aria-live="polite">
          {Chat.busy_label(Map.get(assigns, :busy_stage), @busy_actor)}
        </p>
        <p :if={shown_live != ""} class={"msg msg-#{if @live_actor == "dm", do: "dm", else: "pc"} live-streaming"}>
          <span :if={Chat.show_live_who?(shown_live, @live_actor)} class="who">{@live_actor} ·</span>{if Chat.show_live_who?(shown_live, @live_actor), do: " "}{shown_live}<span class="cursor">▍</span>
        </p>
      </div>
      <button type="button" id="jump-latest" class="ctl-btn jump-latest" hidden>
        {dgettext("ui", "Volver al último turno ↓")}
      </button>
      <div class="game-input-area">
        <p :if={@input_error} id="player-input-error" class="input-error" role="alert">{@input_error}</p>
        <div :if={@status == :paused} class="game-toast pause-banner" role="status">
          <i class="px px-scroll" aria-hidden="true"></i>
          <span class="pause-text">{pause_reason(@chat) || dgettext("ui", "La partida está en pausa.")}</span>
          <button :if={@is_creator} class="ctl-btn ctl-active btn-sm" phx-click="resume">{dgettext("ui", "Reanudar")}</button>
        </div>
        <p :if={@viewer == "dm"} class="dm-view-note">
          {dgettext("ui", "Estás viendo la crónica como DM.")}
          <.link patch={"/games/#{@game_id}"}>{dgettext("ui", "Volver a mi personaje")}</.link>
        </p>
        <div :if={can_act or @my_intent} class="input-notes">
          <div :if={can_act} class="game-toast my-turn-banner" role="status">
            <i class="px px-d20" aria-hidden="true"></i>
            <span>{your_turn_prompt(@viewer)}</span>
            <.action_economy world={@world} name={@viewer} />
          </div>
          <div :if={@my_intent} class="game-toast intent-banner" role="status">
            <i class="px px-quill" aria-hidden="true"></i>
            <span class="intent-text">{dgettext("ui", "Has declarado: «%{intent}»", intent: @my_intent)} <span :if={not @my_turn} class="intent-when">{dgettext("ui", "— se resolverá en tu turno")}</span></span>
            <button class="ctl-btn btn-sm" phx-click="clear_intent">{dgettext("ui", "Borrar")}</button>
          </div>
        </div>
        <.quick_actions :if={can_insert} world={@world} viewer={@viewer} />
        <form
          :if={@viewer != "dm"}
          class={"game-input#{if can_act, do: " is-my-turn", else: ""}"}
          id="player-input"
          phx-hook="PlayerDraft"
          data-draft-key={"dragonex:draft:#{@game_id}:#{@viewer}"}
          phx-change="draft"
          phx-submit="declare"
        >
          <label for="player-input-text" class="game-input-caret" aria-label={dgettext("ui", "Tu acción")}><i class="px px-arrow" aria-hidden="true"></i></label>
          <input
            id="player-input-text"
            aria-label={dgettext("ui", "Tu acción")}
            aria-describedby={if @input_error, do: "player-input-error"}
            name="text"
            value={@pending}
            autocomplete="off"
            disabled={@status == :ended}
            placeholder={placeholder(@my_turn, @busy, @current && (actor_name(@current, @world) || :dm), @status)}
          />
          <button type="submit" class={"btn#{if can_act, do: " btn-primary", else: ""}"} disabled={@status == :ended or String.trim(@pending) == ""}>
            {if can_act, do: dgettext("ui", "Actuar"), else: dgettext("ui", "Declarar")}
          </button>
        </form>
      </div>
    </section>

    <% level_up = level_up_label(@sheets.own, @viewer_character) %>
    <% drawer_label = if @viewer == "dm", do: dgettext("ui", "Fichas del grupo"), else: dgettext("ui", "Ficha de %{name}", name: @viewer) %>
    <button type="button" id="sheet-drawer" class="sheet-drawer-label" phx-click="toggle_sheet" aria-expanded={to_string(@sheet_open)} aria-controls="player-sheets" aria-label={if level_up, do: "#{drawer_label} · #{level_up}", else: drawer_label}>
      <i class="px px-shield" aria-hidden="true"></i>{dgettext("ui", "Ficha")}
      <span :if={level_up}>· {level_up}</span>
    </button>
    <aside id="player-sheets" class={"game-rail game-rail-right#{if @sheet_open, do: " is-open", else: ""}"}>
      <div :if={combat} class="mobile-combat-tracker">
        <.combat_tracker world={@world} current={@current} round={@round} viewer={@viewer} status={@status} />
      </div>
      <div :if={@sheets.own} class={if combat, do: "combat-player-sheet", else: "mobile-player-sheet"}>
        <.detail_sheet card={@sheets.own} world={@world} player={@viewer_character} game_id={@game_id} interactive={can_insert} />
      </div>
      <%= if not combat and @sheets.own != nil do %>
        <h2 :if={@sheets.enemies != []} class="party-heading party-heading-enemies">
          <i class="px px-swords" aria-hidden="true"></i>{dgettext("ui", "Enemigos")} ({length(@sheets.enemies)})
        </h2>
        <div :for={card <- @sheets.enemies} :key={card.name} class="sheet">
          <.sheet world={@world} card={card} active={active_card?(@world, card, @current)} compact={true} interactive={can_insert} viewer={@viewer} status={@status} />
        </div>
        <h2 :if={@sheets.companions != [] and (@sheets.enemies != [] or @sheets.npcs != [])} class="party-heading">
          {party_label} ({length(@sheets.companions)})
        </h2>
        <div :for={card <- @sheets.companions} :key={card.name} class="sheet">
          <.sheet world={@world} card={card} active={active_card?(@world, card, @current)} />
        </div>
        <div :for={card <- @sheets.npcs} :key={card.name} class="sheet">
          <.sheet world={@world} card={card} active={active_card?(@world, card, @current)} />
        </div>
      <% else %>
        <h2 :if={combat and @sheets.companions != []} class="party-heading">{party_label} ({length(@sheets.companions)})</h2>
        <div :for={card <- @sheets.right} :key={card.name} class="sheet">
          <.sheet world={@world} card={card} active={active_card?(@world, card, @current)} compact={card.side == "enemy"} interactive={can_insert} viewer={@viewer} status={@status} />
        </div>
      <% end %>
      <details :if={not combat and @sheets.enemies != []} id="mobile-enemies" class="mobile-party-sheets mobile-enemies" open phx-mounted={Phoenix.LiveView.JS.ignore_attributes("open")}>
        <summary>
          <i class="px px-swords" aria-hidden="true"></i>
          <span>{dgettext("ui", "Enemigos")} ({length(@sheets.enemies)})</span>
        </summary>
        <div class="mobile-party-list">
          <div :for={card <- @sheets.enemies} :key={card.name} class="sheet">
            <.sheet surface="mobile" world={@world} card={card} active={active_card?(@world, card, @current)} compact={true} interactive={can_insert} viewer={@viewer} status={@status} />
          </div>
        </div>
      </details>
      <details :if={@sheets.companions != []} id="mobile-companions" class="mobile-party-sheets" phx-mounted={Phoenix.LiveView.JS.ignore_attributes("open")}>
        <summary>
          <i class="px px-orb" aria-hidden="true"></i>
          <span>{party_label} ({length(@sheets.companions)})</span>
        </summary>
        <div class="mobile-party-list">
          <div :for={card <- @sheets.companions} :key={card.name} class="sheet">
            <.sheet surface="mobile" world={@world} card={card} active={active_card?(@world, card, @current)} />
          </div>
        </div>
      </details>
    </aside>
    </div>

    <Dice.stage
      show={@dice_show}
      mode={@dice_mode}
      rolling={@dice_rolling}
      hand={@dice_hand}
      groups={@dice_groups}
      engine={@dice_engine}
      manual_request={@dice_manual_request}
    />
    """
  end

  # ----------------------------------------------------------- waiting room

  # The waiting room: a lobby where players join, pick heroes, and the creator
  # starts when everyone is ready.
  attr(:game_id, :integer, required: true)
  attr(:game, :map, required: true)
  attr(:is_creator, :boolean, default: false)
  attr(:current_user, :any, default: nil)
  attr(:waiting_heroes, :list, default: [])
  attr(:join_error, :string, default: nil)

  def waiting_room(assigns) do
    ~H"""
    <div class="wr">

      <div class="wr-header">
        <div class="eyebrow">{dgettext("ui", "Sala de espera")}</div>
        <h1>{@game.title}</h1>
        <div class="scene">{(@game.world || %{})["scene"] || ""}</div>
      </div>

      <div class="wr-layout">
        <div class="slots-area">
          <h2 class="section-title">{dgettext("ui", "El grupo")}</h2>
          <div class="slots-circle">
            <% participants = preload_participants(@game) %>

            <%= for p <- participants do %>
              <% you = @current_user && p.user_id == @current_user.id %>
              <div class={"slot-card ready #{if you, do: "you", else: ""}"}>
                <div class="avatar">
                  <i class={"px #{if p.kind == :ai, do: "px-orb", else: "px-shield"}"} aria-hidden="true"></i>
                </div>
                <div class="sname">{if p.side == "dm", do: dgettext("ui", "DM"), else: p.name}</div>
                <div class="shero">{hero_role(p)}</div>
                <div class="sbadge sbadge-ready">{if you, do: dgettext("ui", "TÚ ✓"), else: dgettext("ui", "Listo")}</div>
              </div>
            <% end %>

            <%= for _ <- List.duplicate(nil, @game.open_slots) do %>
              <div class="slot-card empty">
                <div class="avatar"><i class="px px-key" aria-hidden="true"></i></div>
                <div class="sname">{dgettext("ui", "Hueco libre")}</div>
                <div class="sbadge sbadge-empty">{dgettext("ui", "Esperando jugador…")}</div>
              </div>
            <% end %>
          </div>

          <p :if={@join_error} id="lobby-join-error" class="wr-join-error" role="alert">{@join_error}</p>

          <%!-- Hero picker for non-participants --%>
          <%= if @current_user && not participant?(@current_user, participants) and @game.status == :configuring and @game.open_slots > 0 do %>
            <div class="hero-picker">
              <div class="hero-picker-label">{dgettext("ui", "Elige tu héroe para unirte")}</div>
              <div class="hero-grid">
                <%= for hero <- @waiting_heroes do %>
                  <button type="button" class="hero-btn" phx-click="join_with_hero" phx-value-hero_id={hero.id} aria-describedby={@join_error && "lobby-join-error"}>
                    <div class="hn">{hero.name}</div>
                    <div class="hd">{Catalog.race_label(hero.race)} · {Catalog.class_label(hero.class)}</div>
                  </button>
                <% end %>
              </div>
              <div :if={@waiting_heroes == []} class="no-hero">
                {dgettext("ui", "No tienes héroes.")} <a href="/heroes/new">{dgettext("ui", "Forja uno →")}</a>
              </div>
            </div>
          <% end %>
        </div>

        <div class="sidebar">
          <div class="panel">
            <h3><i class="px px-key" aria-hidden="true"></i>{dgettext("ui", "Invitar jugadores")}</h3>
            <div class="info-row">{dgettext("ui", "Comparte el enlace de la partida con tu grupo.")}</div>
            <button class="copy-btn" phx-click="share">{dgettext("ui", "Copiar enlace")}</button>
            <div class="info-row">
              {dngettext("ui", "%{count} hueco libre", "%{count} huecos libres", @game.open_slots)}
            </div>
          </div>

          <div class="panel">
            <%= if @is_creator do %>
              <button class="start-btn" phx-click="start_game"><i class="px px-swords" aria-hidden="true"></i>{dgettext("ui", "¡Empezar partida!")}</button>
              <div class="info-row center">{dgettext("ui", "Puedes empezar aunque queden huecos libres.")}</div>
            <% else %>
              <% joined = participant?(@current_user, participants) %>
              <h3>{if not joined and @game.status == :configuring and @game.open_slots > 0, do: dgettext("ui", "Únete"), else: dgettext("ui", "Estado")}</h3>
              <div class="info-row">
                <%= cond do %>
                  <% joined -> %>{dgettext("ui", "Estás dentro. Esperando a que el creador empiece…")}
                  <% @game.status != :configuring -> %>{dgettext("ui", "La partida ya ha empezado.")}
                  <% @game.open_slots <= 0 -> %>{dgettext("ui", "La sala está completa.")}
                  <% true -> %>{dgettext("ui", "Elige un héroe para unirte.")}
                <% end %>
              </div>
            <% end %>
          </div>

          <div class="panel">
            <h3><i class="px px-scroll" aria-hidden="true"></i>{dgettext("ui", "La aventura")}</h3>
            <div class="info-row"><span class="info-label">{dgettext("ui", "Tono")}</span>{(@game.story_bible || %{})["tone"] || "—"}</div>
            <div class="info-row"><span class="info-label">{dgettext("ui", "Gancho")}</span>{String.slice((@game.story_bible || %{})["hook"] || "", 0, 140)}…</div>
          </div>

          <.link navigate="/" class="nav-link">{dgettext("ui", "← partidas")}</.link>
        </div>
      </div>
    </div>
    """
  end

  defp hero_role(%{side: "dm"}), do: dgettext("ui", "Narrador (IA)")
  defp hero_role(%{kind: :ai}), do: dgettext("ui", "IA")
  defp hero_role(%{kind: :human}), do: dgettext("ui", "Jugador")

  defp preload_participants(game), do: game.participants || []

  defp participant?(nil, _), do: false

  defp participant?(%{id: uid}, participants) do
    Enum.any?(participants, fn p -> p.user_id == uid end)
  end

  # ---------------------------------------------------------------- helpers

  defp sheets(nil, _viewer),
    do: %{own: nil, companions: [], enemies: [], npcs: [], left: [], right: []}

  defp sheets(%World{} = world, viewer) do
    {pcs, scene} =
      world
      |> World.present_characters()
      |> Map.values()
      |> Enum.split_with(&(&1.side == "pc"))

    {own, others} = Enum.split_with(pcs, &(&1.name == viewer))
    companions = Enum.sort_by(others, & &1.name)

    {raw_enemies, raw_npcs} =
      scene
      |> Enum.filter(&(&1.hp > 0))
      |> Enum.split_with(&(&1.side == "enemy"))

    enemies = Enum.sort_by(raw_enemies, & &1.name)
    npcs = raw_npcs |> Enum.sort_by(& &1.name) |> Enum.take(@max_npc_sheets)

    # The tracker takes the left rail in combat. During exploration the
    # player keeps it for their own sheet and the DM splits the group evenly.
    # Living enemies are never truncated; neutral background NPCs stay bounded.
    {left, right} =
      cond do
        world.phase == :combat ->
          {[], companions}

        own != [] ->
          {[], enemies ++ companions ++ npcs}

        true ->
          cards = companions ++ enemies ++ npcs
          {Enum.take_every(cards, 2), Enum.drop_every(cards, 2)}
      end

    %{
      own: List.first(own),
      companions: companions,
      enemies: enemies,
      npcs: npcs,
      left: left,
      right: right
    }
  end

  defp active_card?(%World{} = w, %Character{} = c, current),
    do: World.acting?(w, c.name, current) and c.hp > 0

  defp active_card?(_, _, _), do: false

  # A failed turn pauses the table right after its public note (the raw
  # failure only reaches the DM view); that note is the reason.
  defp pause_reason(chat) do
    case chat |> List.last() |> then(&((&1 && &1.events) || [])) |> List.last() do
      %{kind: "turn_retained", text: text} when text != "" -> text
      _ -> nil
    end
  end

  defp placeholder(_, _, _, :paused), do: dgettext("ui", "Declara tu intención (en pausa)…")
  defp placeholder(_, _, _, :ended), do: dgettext("ui", "La partida ha terminado")
  defp placeholder(true, false, _, _), do: dgettext("ui", "¿Qué haces?")

  defp placeholder(_, _, current, _) when is_binary(current),
    do: dgettext("ui", "Declara tu intención (turno de %{actor})…", actor: current)

  defp placeholder(_, _, :dm, _), do: dgettext("ui", "Declara tu intención (turno del DM)…")

  defp placeholder(_, _, _, _), do: dgettext("ui", "Declara tu intención…")

  # "Es tu turno — ¿qué hace <strong>name</strong>?": the sentence stays whole
  # for translators; the escaped name is wrapped in <strong> before interpolating.
  defp your_turn_prompt(viewer) do
    name =
      viewer
      |> Phoenix.HTML.html_escape()
      |> Phoenix.HTML.safe_to_string()

    Phoenix.HTML.raw(
      dgettext("ui", "Es tu turno — ¿qué hace %{name}?", name: "<strong>#{name}</strong>")
    )
  end
end
