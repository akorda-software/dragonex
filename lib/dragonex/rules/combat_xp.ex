defmodule Dragonex.Rules.CombatXp do
  @moduledoc """
  Experience for a won fight (5e): every hostile of the initiative order
  that ends the fight at 0 hp is worth the SRD XP of its challenge rating, and
  the total is split evenly among the living PCs present (a dead PC earns none). The engine awards it when
  combat ends, so the DM no longer has to remember `grant_xp` (r9 never did).
  Custom creatures without a bestiary kind, and inert targets, are worth 0:
  the DM can still reward those, and non-combat milestones, with `grant_xp`.
  """

  use Gettext, backend: Dragonex.Gettext

  alias Dragonex.{Character, Monsters, World}
  alias Dragonex.Heroes.Progression

  @xp_by_cr %{
    "0" => 10,
    "1/8" => 25,
    "1/4" => 50,
    "1/2" => 100,
    "1" => 200,
    "2" => 450,
    "3" => 700,
    "4" => 1_100,
    "5" => 1_800
  }

  @type award :: %{total: pos_integer(), each: pos_integer(), pcs: [String.t()]}

  @doc "The award of the fight in progress, or nil when nothing defeated is worth XP."
  @spec award(World.t()) :: award() | nil
  def award(%World{phase: :combat} = w) do
    total =
      w.initiative_order
      |> Enum.uniq()
      |> Enum.map(&World.present_character(w, &1))
      |> Enum.filter(&defeated_hostile?/1)
      |> Enum.map(&xp_of/1)
      |> Enum.sum()

    pcs =
      w
      |> World.present_characters()
      # r11 forest: the two PCs the orc killed were paid XP for its death.
      |> Enum.filter(fn {name, c} -> c.side == "pc" and not World.dead?(w, name) end)
      |> Enum.map(&elem(&1, 0))
      |> Enum.sort()

    each = if pcs == [], do: 0, else: div(total, length(pcs))
    if each > 0, do: %{total: total, each: each, pcs: pcs}
  end

  def award(_), do: nil

  @doc "XP of one creature by its bestiary kind (0 for custom or inert ones)."
  @spec xp_of(Character.t()) :: non_neg_integer()
  def xp_of(%Character{} = c) do
    with false <- World.inert?(c),
         kind when is_binary(kind) <- Monsters.kind_of(c),
         cr when is_binary(cr) <- Monsters.cr(kind) do
      Map.get(@xp_by_cr, cr, 0)
    else
      _ -> 0
    end
  end

  @doc "Adds the award to each PC's XP. Never levels up."
  @spec apply(World.t(), award() | nil) :: World.t()
  def apply(%World{} = w, nil), do: w

  def apply(%World{} = w, %{each: each, pcs: pcs}) do
    Enum.reduce(pcs, w, fn name, acc ->
      {:ok, acc} = World.grant_xp(name, each).(acc)
      acc
    end)
  end

  @doc "Factual note for the table and the DM, read after the award applied."
  @spec note(award() | nil, World.t()) :: String.t() | nil
  def note(nil, _world), do: nil

  def note(%{total: total, each: each, pcs: pcs}, %World{} = w) do
    ready =
      Enum.filter(pcs, fn name ->
        c = World.character(w, name)
        c && Progression.can_level_up?(c.level || 1, c.xp || 0)
      end)

    base =
      dgettext(
        "engine",
        "Experiencia del combate: %{total} XP, %{each} XP para cada PJ (%{pcs}).",
        total: total,
        each: each,
        pcs: Enum.join(pcs, ", ")
      )

    case ready do
      [] ->
        base

      names ->
        base <>
          " " <>
          dgettext("engine", "Pueden subir de nivel: %{names}.", names: Enum.join(names, ", "))
    end
  end

  defp defeated_hostile?(%Character{side: "enemy", hp: hp}) when is_integer(hp), do: hp <= 0
  defp defeated_hostile?(_), do: false
end
