defmodule Dragonex.Actions.SpareTheDying do
  @moduledoc "Spare the Dying: stabilize living targets without a skill check or healing."
  use Gettext, backend: Dragonex.Gettext
  alias Dragonex.World

  def prepare(world, caster, targets, roller \\ &Dragonex.Dice.roll/1, roll_log \\ nil) do
    with :ok <- unique_targets(targets),
         :ok <- validate_targets(world, targets) do
      expected = Map.take(World.present_characters(world), targets)

      changes =
        for name <- targets do
          hours =
            if not World.stable?(expected[name]),
              do: Dragonex.Actions.recovery_hours(name, roller, roll_log)

          World.stabilize(name, hours)
        end

      change = fn current ->
        if Map.take(World.present_characters(current), targets) == expected,
          do:
            Enum.reduce_while(changes, {:ok, current}, fn change, {:ok, w} ->
              case change.(w) do
                {:ok, next} -> {:cont, {:ok, next}}
                error -> {:halt, error}
              end
            end),
          else:
            {:error,
             dgettext("engine", "los objetivos han cambiado; vuelve a resolver %{spell}",
               spell: spell()
             )}
      end

      message =
        Enum.map_join(
          targets,
          "; ",
          &dgettext("engine", "%{target} queda estable a 0 pg", target: &1)
        )

      {:ok,
       dgettext("engine", "%{caster} conjura %{spell}; %{effects}.",
         caster: caster,
         spell: spell(),
         effects: message
       ), change}
    end
  end

  defp unique_targets(targets) do
    if Enum.uniq(targets) == targets,
      do: :ok,
      else:
        {:error,
         dgettext("engine", "%{spell} requiere objetivos distintos para Twinned", spell: spell())}
  end

  defp validate_targets(world, targets) do
    Enum.reduce_while(targets, :ok, fn target, :ok ->
      character = World.present_character(world, target)

      result =
        cond do
          is_nil(character) ->
            {:error,
             dgettext("engine", "no existe el objetivo presente: %{target}", target: target)}

          String.downcase(character.race || "") in ["undead", "construct"] ->
            {:error,
             dgettext(
               "engine",
               "%{spell} no afecta a constructos ni no-muertos: %{target}",
               spell: spell(),
               target: target
             )}

          true ->
            World.validate_stabilization(world, target, allow_stable: true)
        end

      case result do
        :ok -> {:cont, :ok}
        error -> {:halt, error}
      end
    end)
  end

  defp spell, do: Dragonex.Terms.spell("spare the dying")
end
