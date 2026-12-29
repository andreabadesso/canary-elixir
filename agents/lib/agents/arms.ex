defmodule Agents.Arms do
  @moduledoc """
  What hurts whom: some monsters take no damage at all from the element of a weapon, such
  as wasps from the earth of a snakebite rod. A spell of another element still does.
  """
  alias Agents.{Guide, Reflexes, Spot}

  # `wandType` in items.xml.
  @wands %{
    "earth" => [
      "terra rod",
      "snakebite rod",
      "springsprout rod",
      "muck rod",
      "ogre scepta",
      "falcon rod",
      "cobra rod",
      "jungle wand",
      "sanguine rod",
      "grand sanguine rod",
      "inferniarch rod",
      "rending inferniarch rod",
      "draining inferniarch rod",
      "siphoning inferniarch rod"
    ],
    "ice" => [
      "hailstorm rod",
      "moonlight rod",
      "northwind rod",
      "shimmer rod",
      "glacial rod",
      "chiller",
      "rod of destruction",
      "deepling ceremonial dagger",
      "deepling fork",
      "soulhexer",
      "lion rod",
      "lion wand",
      "jungle rod",
      "eldritch rod",
      "gilded eldritch rod",
      "naga rod",
      "amber rod"
    ],
    "death" => [
      "necrotic rod",
      "wand of decay",
      "underworld rod",
      "wand of voodoo",
      "wand of dimensions",
      "wand of darkness",
      "soultainter",
      "inferniarch wand",
      "rending inferniarch wand",
      "draining inferniarch wand",
      "siphoning inferniarch wand"
    ],
    "fire" => [
      "wand of inferno",
      "wand of dragonbreath",
      "wand of draconia",
      "wand of everblazing",
      "scorcher",
      "energized limb",
      "eldritch wand",
      "gilded eldritch wand",
      "sanguine coil"
    ],
    "energy" => [
      "wand of cosmic energy",
      "wand of vortex",
      "wand of starstorm",
      "shimmer wand",
      "wand of defiance",
      "sorcerer and druid staff",
      "ferumbras' staff",
      "dream blossom staff",
      "wand of destruction",
      "falcon wand",
      "cobra wand",
      "naga wand",
      "grand sanguine coil",
      "amber wand"
    ]
  }
  @elements for {element, names} <- @wands, name <- names, into: %{}, do: {name, element}

  # Those that hit one monster, best first.
  @strikes [
    {"exori vis", "energy"},
    {"exori flam", "fire"},
    {"exori frigo", "ice"},
    {"exori tera", "earth"},
    {"exori mort", "death"},
    {"exori san", "holy"},
    {"exori con", "physical"},
    {"exori ico", "physical"},
    {"exori pug", "physical"}
  ]
  @element_of Map.new(@strikes)
  # Physical, one tile around: 115 mana for each to lose about what a blow does.
  @sweeps ["exori", "exori mas pug"]
  @enough 3

  @doc "The element its weapon hits with."
  def element(%{"worn" => worn}), do: Enum.find_value(worn, "physical", &@elements[&1])

  @doc "Whether its weapon does nothing at all to such a monster."
  def useless?(me, monster), do: Guide.immune?(monster, element(me))

  @doc "What a bow it holds shoots, or nil."
  def ammunition(%{"worn" => worn}) do
    cond do
      Enum.any?(worn, &(&1 =~ "crossbow")) -> "bolt"
      Enum.any?(worn, &(&1 =~ ~r/\bbow\b/)) -> "arrow"
      true -> nil
    end
  end

  @doc "Whether its weapon does nothing to such a monster now, be it for want of anything to shoot."
  def idle?(me, monster), do: useless?(me, monster) or empty?(me)

  @doc "Whether it holds a bow and has nothing at all to shoot with it."
  def empty?(me), do: empty?(me, ammunition(me))

  defp empty?(_, nil), do: false
  defp empty?(me, kind), do: me["quiver"] in [nil, 0] and not Enum.any?(me["carried"], &(&1.name == kind))

  @doc "Those of the spells that do hurt such a monster."
  def hurting(spells, monster), do: Enum.reject(spells, &Guide.immune?(monster, @element_of[&1]))

  @doc "The attack spells it has the level for and that hurt such a monster, best first."
  def spells(me, monster) do
    known = Guide.spells(me["vocation"], me["level"])
    for({words, _} <- @strikes, words in known, do: words) |> hurting(monster)
  end

  @doc """
  The spell that hits all around it, when enough monsters stand there to be worth the mana
  it has, or nil. Not with somebody else among them.
  """
  def sweep(me) do
    here = Spot.at(me["pos"])
    beside = Enum.filter(me["creatures"], &(Spot.distance(Spot.at(&1), here) == 1))

    foes =
      Enum.count(beside, &(&1["kind"] == "monster" and !&1["master"] and not Guide.immune?(&1["name"], "physical")))

    if foes >= @enough and Enum.all?(beside, &(&1["kind"] == "monster")) do
      known = Guide.spells(me["vocation"], me["level"])
      Enum.find(@sweeps, &(&1 in known and me["mana"] >= Guide.mana(&1)))
    end
  end

  @doc """
  Whether nothing it has hurts such a monster: neither the weapon nor a spell it can pay
  for now, or after a drink.
  """
  def helpless?(me, monster) do
    idle?(me, monster) and
      not Enum.any?(spells(me, monster), &(me["mana"] >= Guide.mana(&1) or Reflexes.mana_potion(me) != nil))
  end
end
