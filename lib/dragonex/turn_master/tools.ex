defmodule Dragonex.TurnMaster.Tools do
  @moduledoc """
  Orchestration tools for the TurnMaster agent.

  The typed decision and the callable tools share the same target and combat
  checks. The Game applies the returned decision after a successful beat.
  """

  use ExAgent.Tools
  use Gettext, backend: Dragonex.Gettext

  alias Dragonex.TurnMaster.Decision
  alias Dragonex.World

  @doc "Give the turn / the floor to the participant (default tool)."
  deftool give_turn_to(ctx, participant :: String.t()) do
    submit(:give_turn_to, ctx, participant)
  end

  @doc """
  Dramatic interruption in combat: the participant gets a mini-turn and the
  flow then returns to the interrupted actor. It does not spend the reactor's
  main turn in the round.
  """
  deftool cut_in(ctx, participant :: String.t()) do
    submit(:cut_in, ctx, participant)
  end

  @doc """
  Out-of-order reaction (opportunity attack, reactive Shield, etc.).
  Mini-turn; it does not spend the reactor's main turn.
  """
  deftool react(ctx, participant :: String.t()) do
    submit(:react, ctx, participant)
  end

  @doc "Explicitly hand over to the DM (open/close a scene, environment, NPC voice)."
  deftool pass_to_dm(ctx) do
    submit(:pass_to_dm, ctx, nil)
  end

  @doc "Close the combat encounter/scene and return the party to exploration."
  deftool end_scene(ctx) do
    submit(:end_scene, ctx, nil)
  end

  # ----------------------------------------------------------------- helpers

  @doc "Validate an orchestration choice against the current roster and scene."
  def decision(action, ctx, participant) do
    with {:ok, to} <- target(action, ctx, participant), do: {:ok, %{action: action, to: to}}
  end

  defp target(action, _, _) when action in [:pass_to_dm, :end_scene], do: {:ok, "dm"}
  defp target(:give_turn_to, ctx, participant), do: resolve_target(ctx, participant)

  defp target(action, ctx, participant) when action in [:cut_in, :react] do
    with :ok <- require_combat(ctx), do: resolve_target(ctx, participant)
  end

  defp submit(action, ctx, participant) do
    with {:ok, choice} <- decision(action, ctx, participant) do
      pid = ctx.deps[:decision]
      if is_pid(pid), do: Decision.record(pid, choice)
      {:ok, confirmation(choice)}
    end
  end

  defp confirmation(%{action: :give_turn_to, to: to}),
    do: dgettext("engine", "turno entregado a %{to}", to: to)

  defp confirmation(%{action: :cut_in, to: to}),
    do: dgettext("engine", "%{to} interrumpe", to: to)

  defp confirmation(%{action: :react, to: to}), do: dgettext("engine", "%{to} reacciona", to: to)
  defp confirmation(%{action: :pass_to_dm}), do: dgettext("engine", "turno entregado al DM")

  defp confirmation(%{action: :end_scene}),
    do: dgettext("engine", "escena cerrada — vuelve a exploración")

  defp require_combat(ctx) do
    case world(ctx) do
      %World{phase: :combat} -> :ok
      _ -> {:error, dgettext("engine", "cut_in/react solo en combate")}
    end
  end

  # Validate the chosen target AND canonicalize it: LLMs happily emit
  # `"thane"`, `" thane "` or `"THANE"` for the participant `"Thane"`. We match
  # case-insensitively (trim included) and record the roster's canonical name,
  # so the Game's `Session.handoff/2` always receives a real participant id
  # instead of a near-miss that would fall through to WorldDriven.
  defp resolve_target(ctx, name) when is_binary(name) do
    name = String.trim(name)
    world = world(ctx)
    roster = participants(ctx)
    down = String.downcase(name)

    canonical =
      roster
      |> Kernel.++(Map.keys(world.characters))
      # "dm" is always a valid target (prompt rule 5), even in unit tests that
      # pass no roster.
      |> Kernel.++(["dm"])
      |> Enum.uniq()
      |> Enum.find(&(String.downcase(&1) == down))

    cond do
      name == "" ->
        {:error, dgettext("engine", "participante vacío")}

      canonical != nil ->
        with {:error, reason} <- check_vitality(world, canonical),
             do: {:error, reason <> options_hint(ctx, world)}

      roster != [] ->
        {:error, dgettext("engine", "%{name} no es un participante de esta partida", name: name)}

      true ->
        {:error, dgettext("engine", "%{name} no existe en la escena", name: name)}
    end
  end

  defp resolve_target(_ctx, name),
    do: {:error, dgettext("engine", "%{name} no es un participante válido", name: inspect(name))}

  # Who can take the turn instead, so a rejected choice does not repeat.
  defp options_hint(ctx, world) do
    case (participants(ctx) ++ ["dm"])
         |> Enum.uniq()
         |> Enum.filter(&match?({:ok, _}, check_vitality(world, &1))) do
      [] ->
        ""

      names ->
        " " <>
          dgettext("engine", "Pueden recibir el turno: %{names}.", names: Enum.join(names, ", "))
    end
  end

  defp check_vitality(world, name) do
    cond do
      not Map.has_key?(world.characters, name) ->
        # Roster-only participant (e.g. "dm") — nothing to vitality-check.
        {:ok, name}

      not World.present?(world, name) ->
        {:error,
         dgettext("engine", "%{name} está fuera de escena — elige un combatiente presente",
           name: name
         )}

      World.dead?(world, name) ->
        {:error, dgettext("engine", "%{name} está muerto — elige a otro", name: name)}

      World.down?(world, name) and world.phase == :combat ->
        # Downed PCs still take death-save turns; enemies at 0 are skipped.
        case World.character(world, name) do
          %{side: "pc"} = pc ->
            if World.stable?(pc),
              do:
                {:error,
                 dgettext("engine", "%{name} está estable e inconsciente — elige a otro",
                   name: name
                 )},
              else: {:ok, name}

          _ ->
            {:error, dgettext("engine", "%{name} está caído — elige a otro", name: name)}
        end

      true ->
        {:ok, name}
    end
  end

  defp world(ctx) do
    case ctx.deps do
      %{world: %World{} = w} -> w
      _ -> World.new()
    end
  end

  defp participants(ctx) do
    case ctx.deps do
      %{participants: list} when is_list(list) -> list
      _ -> []
    end
  end
end
