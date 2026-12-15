defmodule Dragonex.Game.AttackResolution do
  @moduledoc """
  r12 F #102, #218: in combat, on their own turn, a human declared an attack
  on a present hostile and the resolver closed without any tool. The closure
  is bounced once per beat; the second closure goes through, so a declaration
  that truly cannot be resolved (out of reach, a condition not met) still
  gets its explanation.
  """

  alias Dragonex.{Character, Events, RollLog, World}
  alias Dragonex.Game.SessionState
  alias ExAgent.Session.SharedState

  @guard "attack_resolution"

  # Melee verbs the narrower consequence detector leaves out («le clavo la
  # daga», «arremeto contra el orco», "I lunge at the wolf"). Not «cortarle»:
  # r14 F #63 «para cortarle la retirada» is a move, and the bounce made the
  # resolver throw a dagger nobody declared.
  @strike ~r/\b(?:clav(?:o|arle|ar)|hund(?:o|irle|ir)|acuchill(?:o|ar)|asest(?:o|ar)|descarg(?:o|ar)|ensart(?:o|ar)|embist(?:o|e)|embestir|arremet(?:o|er)|carg(?:o|ar) contra|tajo|rajo|lunge|lunges|thrust|thrusts|slash|slashes|hack|hacks|cleave|cleaves|smash|smashes|hit|hits|charge at|charges at|swing at|swings at)\b/iu

  @doc "True (and noted, so only once) when the closure owes the declared attack."
  def unresolved?(%{
        state: %SharedState{} = shared,
        beat: %{actor: actor, human_declaration: text},
        roll_log: %RollLog{recorder: recorder} = log
      })
      when is_binary(text) and text != "" and is_pid(recorder) do
    world = SessionState.world!(shared)

    owed? =
      world.phase == :combat and world.current_combatant == actor and
        attack_on_hostile?(text, world, actor) and not engaged?(recorder)

    if owed?, do: RollLog.note_rejection(log, @guard, "unresolved attack")
    owed?
  rescue
    _ -> false
  catch
    :exit, _ -> false
  end

  def unresolved?(_deps), do: false

  # Dice, a rejection or a replayed result: the engine already saw it. The
  # guard's own note counts too, so it bounces once.
  defp engaged?(recorder) do
    RollLog.entries(recorder) != [] or RollLog.rejections(recorder) != [] or
      RollLog.replays(recorder) != []
  end

  defp attack_on_hostile?(text, world, actor) do
    own = Events.own_action_text(text)
    attack_on_hostile?(text, own, world, actor)
  end

  defp attack_on_hostile?(text, own, world, actor) do
    not String.ends_with?(String.trim_trailing(text, ~s(»"” )), "?") and
      (Events.declares_attack_or_spell?(own) or Regex.match?(@strike, own)) and
      hostile_named?(own, world, actor)
  end

  # A living hostile named in the declaration by any word of its name or kind
  # («el orco» for «Orco marcado»).
  defp hostile_named?(text, world, actor) do
    side = World.present_character(world, actor) |> then(&(&1 && &1.side))
    lowered = String.downcase(text)

    Enum.any?(World.present_characters(world), fn {name, %Character{} = c} ->
      c.side != side and c.side != "pc" and (c.hp || 0) > 0 and
        Enum.any?(words(name) ++ words(Dragonex.Monsters.kind_of(c)), fn word ->
          Regex.match?(~r/(?<!\p{L})#{Regex.escape(word)}/u, lowered)
        end)
    end)
  end

  defp words(nil), do: []

  defp words(name) do
    name
    |> String.downcase()
    |> String.split(~r/[\s_-]+/u, trim: true)
    |> Enum.filter(&(String.length(&1) >= 3))
  end
end
