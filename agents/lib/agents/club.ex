defmodule Agents.Club do
  @moduledoc """
  What a synthetic mage hits with while there is no mana for the wand. Without mana, a
  potion or money a wand does nothing, not even to a rotworm in the way to the temple,
  and bare hands do next to nothing. A morning star needs no level and kills one in a
  quarter of a minute. The world gives it; it goes away with the first mana.
  """
  alias Agents.{Acts, Body, Hunt, Link, Reflexes, Spot, Tidy}

  @club 3282
  @name "morning star"
  # Enough for a fight, and well above what counts as nothing.
  @mana 25

  @doc "Whether there is neither mana nor a potion for the wand, in the hand or put away."
  def spent?(me), do: Reflexes.spent?(me) or (held?(me) and not ready?(me))

  @doc "Whether it holds the club."
  def held?(me), do: @name in me["worn"] and me["vocation"] =~ ~r/sorcerer|druid/i

  @doc "The wands and rods it carries, by name."
  def wands(me), do: for(%{name: name} <- me["carried"], name =~ ~r/\b(wand|rod)\b/, uniq: true, do: name)

  @doc "Takes the club instead of a wand without mana."
  def take_up(name) do
    if Reflexes.spent?(Body.look_in_bags(name)) do
      me = Tidy.tidy(name)

      if Acts.count(me, @club) == 0 do
        Hunt.make_room(name)
        Link.order("provide", %{id: me["id"], gear: %{}, bag: [%{id: @club, count: 1}]})
      end

      hand(name, @club)
    end
  end

  @doc "Takes the wand again once there is mana, and answers with what the character has then."
  def put_away(name, me) do
    wand = held?(me) and ready?(me) and Enum.find(me["carried"], &(&1.name in wands(me)))

    if wand do
      hand(name, wand.id)
      # Only from the bag: if the hand did not let go of it, it stays there.
      me = Body.look_in_bags(name)

      if not held?(me),
        do: Acts.act(name, "move", %{item: %{id: @club}, to: Spot.json(Spot.at(me["pos"])), count: 1})

      Body.look_in_bags(name)
    else
      me
    end
  end

  defp ready?(me), do: me["mana"] >= me["maxMana"] * @mana / 100 or Reflexes.mana_potion(me) != nil

  defp hand(name, id), do: Acts.act(name, "move", %{item: %{id: id}, to: %{slot: "left_hand"}, count: 1})
end
