defmodule Dragonex.Heroes.Backgrounds do
  @moduledoc """
  The SRD 5.1 Acolyte and nine original Dragonex backgrounds.

  Each background grants **two skill proficiencies** and a small set of starting
  equipment. The builder merges the background skills with the class skill
  picks and adds the background gear to the inventory.

  The skill proficiencies from a background are **extra** — they don't count
  against the class's skill-pick budget. Per 5e, background skills that overlap
  with class-chosen skills let you pick a replacement, but the builder keeps it
  simple: duplicates are just skipped.
  """

  @type background :: %{
          key: String.t(),
          name: String.t(),
          skills: [String.t()],
          equipment: [map()],
          feature: String.t(),
          extra_languages: non_neg_integer()
        }

  @spec get(String.t()) :: {:ok, background()} | {:error, String.t()}
  def get(key) when is_binary(key) do
    key = Dragonex.Heroes.CatalogAliases.background(key)

    case Enum.find(all(), &(&1.key == key)) do
      nil -> {:error, "unknown background: #{key}"}
      bg -> {:ok, bg}
    end
  end

  @doc "All background keys."
  @spec keys() :: [String.t()]
  def keys, do: Enum.map(all(), & &1.key)

  @spec all() :: [background()]
  defp all do
    [
      %{
        key: "acolyte",
        name: "Acolyte",
        skills: ["insight", "religion"],
        equipment: [
          %{gear: "holy symbol"},
          %{gear: "prayer book"},
          %{ammo: "sticks of incense", qty: 5},
          %{gear: "vestments"},
          %{gear: "clothes, common"}
        ],
        feature: "shelter_of_the_faithful",
        extra_languages: 2
      },
      %{
        key: "lockside courier",
        name: "Lockside Courier",
        skills: ["deception", "stealth"],
        equipment: [
          %{gear: "crowbar"},
          %{gear: "dark, common clothes with hood"},
          %{ammo: "daggers", qty: 2}
        ],
        feature: "canal_signals",
        extra_languages: 0
      },
      %{
        key: "flood warden",
        name: "Flood Warden",
        skills: ["animal_handling", "survival"],
        equipment: [
          %{gear: "artisan's tools"},
          %{gear: "shovel"},
          %{gear: "iron pot"},
          %{gear: "clothes, common"}
        ],
        feature: "a_dry_hearth",
        extra_languages: 0
      },
      %{
        key: "seal custodian",
        name: "Seal Custodian",
        skills: ["history", "persuasion"],
        equipment: [
          %{gear: "fine clothes"},
          %{gear: "signet ring"},
          %{ammo: "scroll of pedigree", qty: 1}
        ],
        feature: "gatehouse_welcome",
        extra_languages: 0
      },
      %{
        key: "ash archivist",
        name: "Ash Archivist",
        skills: ["arcana", "history"],
        equipment: [
          %{gear: "bottle of black ink"},
          %{gear: "quill"},
          %{ammo: "letters", qty: 1},
          %{gear: "clothes, common"}
        ],
        feature: "index_of_embers",
        extra_languages: 0
      },
      %{
        key: "bellwatch veteran",
        name: "Bellwatch Veteran",
        skills: ["athletics", "intimidation"],
        equipment: [
          %{gear: "rank insignia"},
          %{gear: "trophy"},
          %{ammo: "daggers", qty: 1},
          %{gear: "clothes, common"}
        ],
        feature: "watchhouse_oath",
        extra_languages: 0
      },
      %{
        key: "mirror hawker",
        name: "Mirror Hawker",
        skills: ["deception", "sleight_of_hand"],
        equipment: [%{gear: "fine clothes"}, %{gear: "disguise kit"}, %{gear: "tools of the con"}],
        feature: "borrowed_signature",
        extra_languages: 0
      },
      %{
        key: "lantern dancer",
        name: "Lantern Dancer",
        skills: ["acrobatics", "performance"],
        equipment: [
          %{focus: "musical instrument"},
          %{gear: "fine clothes"},
          %{gear: "favor of an admirer"}
        ],
        feature: "a_place_by_the_stage",
        extra_languages: 0
      },
      %{
        key: "saltcell tender",
        name: "Saltcell Tender",
        skills: ["medicine", "religion"],
        equipment: [
          %{gear: "scroll case"},
          %{gear: "winter blanket"},
          %{gear: "herbalism kit"},
          %{gear: "clothes, common"}
        ],
        feature: "salt_chronicle",
        extra_languages: 0
      },
      %{
        key: "cairn walker",
        name: "Cairn Walker",
        skills: ["athletics", "survival"],
        equipment: [
          %{gear: "staff"},
          %{gear: "hunting trap"},
          %{gear: "trophy"},
          %{gear: "clothes, traveler's"}
        ],
        feature: "trail_memory",
        extra_languages: 0
      }
    ]
  end
end
