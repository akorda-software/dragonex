defmodule Dragonex.Heroes.CatalogAliases do
  @moduledoc """
  Catalogue keys used by earlier character sheets and creation drafts.
  Unknown values pass through so custom content keeps its identity.
  """

  @race %{
    "dark elf" => "glassdeep elf",
    "dark elf (drow)" => "glassdeep elf",
    "drow" => "glassdeep elf",
    "elfo de los bosques" => "reedbank elf",
    "elfo oscuro (drow)" => "glassdeep elf",
    "enano de montaña" => "kiln dwarf",
    "forest gnome" => "mothbell gnome",
    "gnomo de los bosques" => "mothbell gnome",
    "mediano recio" => "brine halfling",
    "mountain" => "kiln dwarf",
    "mountain dwarf" => "kiln dwarf",
    "stout" => "brine halfling",
    "stout halfling" => "brine halfling",
    "wood elf" => "reedbank elf"
  }

  @background %{
    "animador" => "lantern dancer",
    "charlatan" => "mirror hawker",
    "charlatán" => "mirror hawker",
    "criminal" => "lockside courier",
    "entertainer" => "lantern dancer",
    "ermitaño" => "saltcell tender",
    "folk hero" => "flood warden",
    "forastero" => "cairn walker",
    "hermit" => "saltcell tender",
    "héroe del pueblo" => "flood warden",
    "noble" => "seal custodian",
    "outlander" => "cairn walker",
    "sabio" => "ash archivist",
    "sage" => "ash archivist",
    "soldado" => "bellwatch veteran",
    "soldier" => "bellwatch veteran"
  }

  @trait %{
    "drow magic" => "glassdeep_charms",
    "drow weapon training" => "tunnel_arms",
    "drow_magic" => "glassdeep_charms",
    "drow_weapon_training" => "tunnel_arms",
    "dwarven armor training" => "kiln_plate_training",
    "dwarven_armor_training" => "kiln_plate_training",
    "entrenamiento con armas drow" => "tunnel_arms",
    "entrenamiento en armaduras (enano)" => "kiln_plate_training",
    "fleet of foot" => "bank_runner",
    "fleet_of_foot" => "bank_runner",
    "hablar con bestias pequeñas" => "burrow_speech",
    "ilusionista nato" => "mothlight_images",
    "ligerito" => "bank_runner",
    "magia drow" => "glassdeep_charms",
    "mask of the wild" => "reed_blind",
    "mask_of_the_wild" => "reed_blind",
    "máscara de la naturaleza" => "reed_blind",
    "natural illusionist" => "mothlight_images",
    "natural_illusionist" => "mothlight_images",
    "resiliencia recia" => "brineborn_vigor",
    "sensibilidad a la luz solar" => "daylight_glare",
    "speak with small beasts" => "burrow_speech",
    "speak_with_small_beasts" => "burrow_speech",
    "stout resilience" => "brineborn_vigor",
    "stout_resilience" => "brineborn_vigor",
    "sunlight sensitivity" => "daylight_glare",
    "sunlight_sensitivity" => "daylight_glare",
    "superior darkvision" => "deepglass_sight",
    "superior_darkvision" => "deepglass_sight",
    "visión en la oscuridad superior" => "deepglass_sight"
  }

  @feature %{
    "by popular demand" => "a_place_by_the_stage",
    "by_popular_demand" => "a_place_by_the_stage",
    "contacto criminal" => "canal_signals",
    "criminal contact" => "canal_signals",
    "criminal_contact" => "canal_signals",
    "descubrimiento" => "salt_chronicle",
    "discovery" => "salt_chronicle",
    "errante" => "trail_memory",
    "false identity" => "borrowed_signature",
    "false_identity" => "borrowed_signature",
    "hospitalidad rústica" => "a_dry_hearth",
    "identidad falsa" => "borrowed_signature",
    "investigador" => "index_of_embers",
    "military rank" => "watchhouse_oath",
    "military_rank" => "watchhouse_oath",
    "por demanda popular" => "a_place_by_the_stage",
    "posición de privilegio" => "gatehouse_welcome",
    "position of privilege" => "gatehouse_welcome",
    "position_of_privilege" => "gatehouse_welcome",
    "rango militar" => "watchhouse_oath",
    "researcher" => "index_of_embers",
    "rustic hospitality" => "a_dry_hearth",
    "rustic_hospitality" => "a_dry_hearth",
    "wanderer" => "trail_memory"
  }

  @spell %{
    "chromatic orb" => "shard chorus",
    "hex" => "ash tithe",
    "maleficio" => "ash tithe",
    "orbe cromático" => "shard chorus",
    "rayo brujo" => "storm stitch",
    "risa histérica de tasha" => "hideous laughter",
    "tasha's hideous laughter" => "hideous laughter",
    "tasha’s hideous laughter" => "hideous laughter",
    "witch bolt" => "storm stitch"
  }

  def race(value), do: lookup(@race, value)
  def background(value), do: lookup(@background, value)
  def trait(value), do: lookup(@trait, value)
  def feature(value), do: lookup(@feature, value)
  def spell(value), do: lookup(@spell, value)

  defp lookup(aliases, value) when is_binary(value),
    do: Map.get(aliases, String.downcase(value), value)

  defp lookup(_aliases, value), do: value
end
