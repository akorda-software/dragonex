defmodule Dragonex.Rules.Conditions do
  @moduledoc """
  5e condition → attack / save / check effects.

  Combines condition sources with the model's requested mode using RAW
  cancellation: any advantage + any disadvantage = `:normal`.

  Auto-fail STR/DEX saves (paralyzed, stunned, unconscious, petrified) skip
  the roll. Death saves are not ability saves and are not adjusted here.

  Danger Sense: a barbarian L2+ has advantage on DEX saves through
  every route that consults `save_mode/3`. The RAW "unless incapacitated"
  cutoff is the auto-fail set: those conditions short-circuit STR/DEX
  saves before the advantage is computed.

  v1 simplifications: frightened always applies (no line-of-sight to the
  source); blinded/deafened do not auto-fail checks (the engine does not
  know if a check requires sight/hearing); spell attacks are treated as
  ranged for prone.
  """

  alias Dragonex.Character

  @type mode :: :normal | :advantage | :disadvantage
  @type save_outcome :: :auto_fail | {:roll, mode()}

  @attack_self_disadvantage ~w(poisoned frightened blinded restrained prone)
  @attack_self_advantage ~w(invisible hidden)
  @attack_vs_advantage ~w(blinded stunned paralyzed unconscious restrained petrified faerie_fire)
  # r12 B-3: a hidden PC was attacked as if seen. Unseen is unseen.
  @attack_vs_disadvantage ~w(invisible hidden)
  @check_disadvantage ~w(poisoned frightened)
  @auto_fail_saves ~w(paralyzed stunned unconscious petrified)

  @doc """
  Effective attack-roll mode for `attacker` vs `target`.

  Reckless Attack: melee Strength attacks by a reckless attacker have
  advantage; any attack against a reckless target has advantage. Combines
  with conditions via `combine/2`. `guided: true` adds Guiding Bolt's
  advantage before cancellation: an extra advantage never overrides an
  existing disadvantage, even when other sources already cancelled it.
  `in_melee: true` on a ranged attack is the RAW disadvantage for shooting
  with a conscious hostile within 5 feet (see `threatening_foe?/1`).
  """
  @spec attack_mode(Character.t(), Character.t(), keyword()) :: mode()
  def attack_mode(%Character{} = attacker, %Character{} = target, opts \\ []) do
    requested = Keyword.get(opts, :requested, :normal)
    ranged? = Keyword.get(opts, :ranged, false) == true
    attacker_conds = names(attacker)
    target_conds = names(target)

    advantage? =
      requested == :advantage or
        Keyword.get(opts, :guided, false) == true or
        Enum.any?(attacker_conds, &(&1 in @attack_self_advantage)) or
        target_grants_attack_advantage?(target_conds, ranged?) or
        reckless_attacker_advantage?(attacker, opts) or
        target.reckless == true

    disadvantage? =
      requested == :disadvantage or Keyword.get(opts, :long_range, false) or
        (ranged? and Keyword.get(opts, :in_melee, false) == true) or
        Enum.any?(attacker_conds, &(&1 in @attack_self_disadvantage)) or
        target_grants_attack_disadvantage?(target_conds, ranged?) or
        dodging?(target) or
        charmed_attacker?(attacker, target)

    combine(advantage?, disadvantage?)
  end

  @doc """
  Save outcome for `target` on `ability`. Auto-fail short-circuits STR/DEX.

  Danger Sense: barbarian L2+ gets advantage on DEX saves (combined
  via `combine/2` — a condition's disadvantage, e.g. restrained, cancels
  to normal). Incapacitating conditions never reach this advantage: the
  auto-fail set short-circuits DEX saves first.

  Gnome Cunning: `gnome_advantage: true` adds one more advantage
  source for mental saves (INT/WIS/CHA against magic — the cast_spell and
  turn_undead sites inject it); it cancels against any disadvantage
  (Heightened, conditions) through the same `combine/2`.

  Dwarven Resilience: `dwarf_advantage: true` adds one more
  advantage source for saves against poison (the cast_spell :save branch
  injects it when the spell's damage_type is "poison" and the target is
  a dwarf — any save ability); same `combine/2` cancellation.
  """
  @spec save_mode(Character.t(), atom(), mode(), keyword()) :: save_outcome()
  def save_mode(%Character{} = target, ability, requested \\ :normal, opts \\ []) do
    conds = names(target)

    if ability in [:str, :dex] and Enum.any?(conds, &(&1 in @auto_fail_saves)) do
      :auto_fail
    else
      advantage? =
        requested == :advantage or danger_sense?(target, ability) or
          Keyword.get(opts, :gnome_advantage) == true or
          Keyword.get(opts, :dwarf_advantage) == true

      advantage? = advantage? or (ability == :dex and dodging?(target))

      disadvantage? =
        requested == :disadvantage or (ability == :dex and "restrained" in conds)

      {:roll, combine(advantage?, disadvantage?)}
    end
  end

  @doc """
  Effective ability-check mode for `character`. Pass `skill: "stealth"` so
  armour that hinders Stealth (chain mail, scale mail…) imposes disadvantage.
  """
  @spec check_mode(Character.t(), atom(), mode(), keyword()) :: mode()
  def check_mode(%Character{} = character, ability, requested \\ :normal, opts \\ []) do
    conds = names(character)

    advantage? =
      requested == :advantage or (ability == :str and character.raging == true)

    disadvantage? =
      requested == :disadvantage or Enum.any?(conds, &(&1 in @check_disadvantage)) or
        (Keyword.get(opts, :skill) == "stealth" and noisy_armor?(character))

    combine(advantage?, disadvantage?)
  end

  @doc "Whether `character` carries armour that imposes disadvantage on Stealth."
  @spec noisy_armor?(Character.t()) :: boolean()
  def noisy_armor?(%Character{inventory: inventory}) when is_list(inventory) do
    Enum.any?(inventory, fn
      %{kind: kind, name: name} when kind in ["armor", :armor] and is_binary(name) ->
        match?(
          %{stealth_disadvantage: true},
          Dragonex.Heroes.Equipment.armor(String.downcase(String.trim(name)))
        )

      _ ->
        false
    end)
  end

  def noisy_armor?(_), do: false

  @doc """
  Condition names in force for `character`, including the ones RAW derives
  from its state: a PC at 0 hp who is not dead is unconscious (and falls
  prone), so attacks against them gain advantage, melee hits auto-crit and
  STR/DEX saves auto-fail even if nobody recorded the conditions.
  """
  @spec names(Character.t()) :: [String.t()]
  def names(%Character{} = character) do
    recorded = Character.condition_names(character)

    if dying_or_stable?(character),
      do: Enum.uniq(recorded ++ ~w(unconscious prone)),
      else: recorded
  end

  def names(other), do: Character.condition_names(other)

  defp dying_or_stable?(%Character{side: "pc", hp: hp, max_hp: max, death_saves: saves})
       when is_integer(hp) and hp <= 0 and is_integer(max) and max > 0,
       do: not (is_map(saves) and (saves[:fails] || 0) >= 3)

  defp dying_or_stable?(_), do: false

  @doc "A creature that still threatens its reach: conscious and not incapacitated."
  @spec threatening_foe?(Character.t()) :: boolean()
  def threatening_foe?(%Character{} = c),
    do: (c.hp || 0) > 0 and not Enum.any?(names(c), &(&1 in ["incapacitated" | @auto_fail_saves]))

  @doc "5e cancellation: any advantage + any disadvantage = normal."
  @spec combine(boolean(), boolean()) :: mode()
  def combine(true, true), do: :normal
  def combine(true, false), do: :advantage
  def combine(false, true), do: :disadvantage
  def combine(false, false), do: :normal

  # Danger Sense: barbarian L2+ gains advantage on DEX saves. The
  # incapacitating conditions modeled here (@auto_fail_saves) auto-fail DEX
  # and short-circuit in save_mode/3, so the defensive re-check below is the
  # RAW "unless incapacitated" cutoff for v1.
  defp danger_sense?(%Character{} = target, :dex) do
    target.class == "barbarian" and (target.level || 1) >= 2 and
      not Enum.any?(names(target), &(&1 in @auto_fail_saves))
  end

  defp danger_sense?(_target, _ability), do: false

  defp reckless_attacker_advantage?(%Character{} = attacker, opts) do
    attacker.reckless == true and
      Keyword.get(opts, :ranged, false) != true and
      uses_strength?(attacker, opts)
  end

  defp uses_strength?(%Character{} = attacker, opts) do
    ability = Keyword.get(opts, :attack_ability, :str)
    finesse? = Keyword.get(opts, :finesse, false) == true

    cond do
      finesse? ->
        Character.modifier(attacker, :str) >= Character.modifier(attacker, :dex)

      ability in [:str, "str"] ->
        true

      true ->
        false
    end
  end

  defp target_grants_attack_advantage?(conds, ranged?) do
    (not ranged? and "prone" in conds) or
      Enum.any?(conds, &(&1 in @attack_vs_advantage))
  end

  # The charmed creature has disadvantage only when attacking its charmer.
  defp charmed_attacker?(%Character{} = attacker, %Character{} = target) do
    Enum.any?(attacker.conditions || [], fn
      %{"condition" => "charmed", "source" => "charm_person:" <> name} -> name == target.name
      _ -> false
    end)
  end

  @doc """
  Dodge (5e action): until the start of the dodger's next turn, attacks
  against them have disadvantage and their DEX saves have advantage. A
  creature at 0 HP or incapacitated loses the benefit.
  """
  @spec dodging?(Character.t()) :: boolean()
  def dodging?(%Character{} = c) do
    conds = names(c)

    "dodging" in conds and (c.hp || 0) > 0 and
      not Enum.any?(conds, &(&1 in ~w(incapacitated stunned paralyzed petrified unconscious)))
  end

  def dodging?(_), do: false

  defp target_grants_attack_disadvantage?(conds, ranged?) do
    (ranged? and "prone" in conds) or
      Enum.any?(conds, &(&1 in @attack_vs_disadvantage))
  end
end
