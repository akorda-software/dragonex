defmodule Dragonex.Rules.Encounter do
  @moduledoc """
  Encounter budget for `spawn_monster`: the engine, not the narrator, keeps a
  fight survivable. Living hostiles present are valued by the XP of their SRD
  challenge rating and scaled up by their number (+50 % per extra creature);
  the party affords 100 XP per PC level (75 at levels 1-2), counted as at
  least three PCs of its average level. A lone
  creature is always allowed up to the party's average level plus one, so a
  story can still field one strong foe (a level-1 party can meet an ogre, not
  a CR 3 beast).

  This is Dragonex's own pacing heuristic, not a reproduction of any published
  encounter table. Creatures outside the bestiary count as zero.
  """

  alias Dragonex.{Character, Monsters, World}

  @xp %{"0" => 10, "1/8" => 25, "1/4" => 50, "1/2" => 100, "1" => 200, "2" => 450, "3" => 700}

  @doc """
  `:ok`; `{:over, details}` when adding a creature of `kind` exceeds the
  budget; or `{:worn, %{hp: current, max: max}}` when the party should not
  face anything new: a PC is down, or the conscious ones are below half their
  hit points (r4 forest: eleven single spawns in a row killed the party).
  """
  @spec check(World.t(), String.t()) :: :ok | {:over, map()} | {:worn, map()}
  def check(%World{} = world, kind) do
    hostiles = world |> hostile_crs() |> Enum.reject(&(&1 == "0"))
    new_cr = Monsters.cr(kind)
    pcs = present_pcs(world)
    levels = for %Character{hp: hp} = c <- pcs, (hp || 0) > 0, do: c.level || 1

    cond do
      new_cr in [nil, "0"] or pcs == [] ->
        :ok

      worn?(pcs) ->
        {:worn, hp_totals(pcs)}

      hostiles == [] and cr_value(new_cr) <= Enum.sum(levels) / length(levels) + 1 ->
        :ok

      true ->
        load = adjusted([new_cr | hostiles])
        # A short table (one human without companions) still affords a
        # three-PC fight at its average level.
        # r14 B: two orcs wiped a level-1 party in three rounds. At levels 1-2
        # a single hit can kill outright, so the per-level allowance is lower.
        per_level = if Enum.sum(levels) / length(levels) <= 2, do: 75, else: 100
        budget = round(per_level * max(Enum.sum(levels), 3 * Enum.sum(levels) / length(levels)))

        if load <= budget,
          do: :ok,
          else: {:over, %{load: load, budget: budget, count: length(hostiles) + 1}}
    end
  end

  @doc """
  True when the living hostiles present are a light fight for this party: at
  most a third of its budget, and the party is not worn. r14 C: five fights
  against one skeleton each, none of them dealing damage.
  """
  @spec light?(World.t()) :: boolean()
  def light?(%World{} = world) do
    pcs = present_pcs(world)
    levels = for %Character{hp: hp} = c <- pcs, (hp || 0) > 0, do: c.level || 1
    hostiles = world |> hostile_crs() |> Enum.reject(&(&1 == "0"))

    if levels == [] or hostiles == [] or worn?(pcs) do
      false
    else
      per_level = if Enum.sum(levels) / length(levels) <= 2, do: 75, else: 100
      budget = per_level * max(Enum.sum(levels), 3 * Enum.sum(levels) / length(levels))
      adjusted(hostiles) * 3 < budget
    end
  end

  @doc "Adjusted XP of a list of challenge ratings."
  @spec adjusted([String.t()]) :: non_neg_integer()
  def adjusted(crs) do
    n = length(crs)
    xp = crs |> Enum.map(&Map.get(@xp, &1, 0)) |> Enum.sum()
    # Each extra creature is another set of attacks: +50 % each, up to ×3.
    round(xp * min(1 + 0.5 * (n - 1), 3))
  end

  defp hostile_crs(world) do
    world
    |> World.present_characters()
    |> Map.values()
    |> Enum.filter(&(&1.side == "enemy" and (&1.hp || 0) > 0))
    |> Enum.map(&(&1 |> Monsters.kind_of() |> then(fn k -> k && Monsters.cr(k) end)))
    |> Enum.reject(&is_nil/1)
  end

  # Living PCs only: the dead no longer fight and no longer count.
  defp present_pcs(world) do
    world
    |> World.present_characters()
    |> Enum.filter(fn {name, c} ->
      match?(%Character{side: "pc"}, c) and not World.dead?(world, name)
    end)
    |> Enum.map(&elem(&1, 1))
  end

  @doc """
  `{:worn, %{hp: current, max: max, fragile: ["Vex 4/10"]}}` when a present PC is at a quarter of
  their hit points or less (half at levels 1-2; down included) or the party
  is below half; `:ok` otherwise. The DM and companion prompts
  use it to offer a respite instead of pressing on.
  """
  @spec party_strain(World.t()) :: :ok | {:worn, map()}
  def party_strain(%World{} = world) do
    pcs = present_pcs(world)

    if pcs != [] and worn?(pcs),
      do: {:worn, Map.put(hp_totals(pcs), :fragile, fragile_names(world))},
      else: :ok
  end

  # r16 F: the note showed the party total (23/29) and the DM answered "the
  # party is only at 23 of 29 and doesn't need one". Name who is fragile.
  defp fragile_names(world) do
    for {name, %Character{side: "pc"} = c} <- World.present_characters(world),
        not World.dead?(world, name),
        fragile?(c),
        do: "#{name} #{max(c.hp || 0, 0)}/#{c.max_hp}"
  end

  defp hp_totals(pcs) do
    %{
      hp: Enum.sum(Enum.map(pcs, &max(&1.hp || 0, 0))),
      max: Enum.sum(Enum.map(pcs, &(&1.max_hp || 0)))
    }
  end

  defp worn?(pcs) do
    hp = pcs |> Enum.map(&max(&1.hp || 0, 0)) |> Enum.sum()
    max = pcs |> Enum.map(&(&1.max_hp || 0)) |> Enum.sum()
    # r8 crypt: Vex woke at 1/10 and the next beat spawned another skeleton.
    # A PC at a quarter of their hit points or less is as fragile as a down one.
    Enum.any?(pcs, &fragile?/1) or (max > 0 and hp * 2 < max)
  end

  # r12 B: Vex (level 1, 4/10) died outright to a third wave: at levels 1-2 a
  # single hit can kill from half HP (massive damage), so half is fragile.
  defp fragile?(%{hp: hp, max_hp: max} = c) when is_integer(max) and max > 0 do
    limit = if (Map.get(c, :level) || 1) <= 2, do: 2, else: 4
    (hp || 0) * limit <= max
  end

  defp fragile?(%{hp: hp}), do: (hp || 0) <= 0

  defp cr_value("1/" <> d), do: 1 / String.to_integer(d)
  defp cr_value(n), do: String.to_integer(n)
end
