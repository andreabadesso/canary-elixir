defmodule Agents.Gear do
  @moduledoc """
  Better things for the gold a synthetic player has earned. `Agents.Outfit` gives clothes and
  a weapon once, and they would wear them for good. In town whoever has enough buys the best
  piece that a merchant nearby sells and puts it on, for every place on the body. What came
  off is loot for the next hunt to sell.
  """
  require Logger
  alias Agents.{Acts, Body, Club, Guide, Hunt, Shop, Spear, Spot, Tidy}

  # From the worst to the best. Whoever wears something else there, or nothing, keeps it so.
  @head for kind <- ~w(leather chain studded brass viking legion soldier steel), do: {kind <> " helmet", 0}
  @legs for kind <- ~w(leather studded chain ranger brass), do: {kind <> " legs", 0}
  @armor for name <- [
               "leather armor",
               "studded armor",
               "chain armor",
               "ranger's cloak",
               "brass armor",
               "scale armor",
               "plate armor"
             ],
             do: {name, 0}
  # With the level that each needs.
  @rods [{"snakebite rod", 6}, {"moonlight rod", 13}, {"necrotic rod", 19}, {"terra rod", 26}, {"springsprout rod", 37}]
  @wands [{"wand of vortex", 6}, {"wand of dragonbreath", 13}, {"wand of decay", 19}, {"wand of cosmic energy", 26}]

  # What is left for potions and the boat.
  @reserve 1_000
  @within 150
  # Plate armor weighs 120.
  @room 150

  @doc "Puts on what is better than what it wears and already in the bag, as monsters drop such things."
  def wear(name) do
    me = Body.look_in_bags(name)

    if not armed_for_now?(me),
      do: for({place, ladder} <- places(me["vocation"]), item = found(me, ladder), do: put_on(name, place, item))

    :ok
  end

  @doc "The best piece on this ladder that is in the bag, if it wears a worse one."
  def found(me, ladder) do
    carried = MapSet.new(me["carried"], & &1.name)

    me |> above(ladder) |> Enum.find_value(fn {item, level} -> me["level"] >= level and item in carried and item end) ||
      nil
  end

  @doc "Buys and puts on what it can pay for. The answer is `:ok` or why a merchant could not be reached."
  def improve(name) do
    me = Body.look_in_bags(name)

    if armed_for_now?(me),
      do: :ok,
      else: me["vocation"] |> places() |> Enum.reduce_while(:ok, fn place, _ -> improve(name, place) end)
  end

  @doc "Whether a merchant nearby sells something better that it can pay for: worth a way through town before a hunt."
  def affordable?(me) do
    not armed_for_now?(me) and
      Enum.any?(places(me["vocation"]), fn {place, ladder} ->
        Process.get({__MODULE__, place}) == nil and better(me, ladder) != nil
      end)
  end

  @doc "The best piece on this ladder that it can pay for, if it wears a worse one: `%{item: _, npc: _, price: _}`."
  def better(me, ladder) do
    here = Spot.at(me["pos"])
    money = me["gold"] + me["bank"] - @reserve
    # What is better, in the bag and not worn could not be put on, and nothing else can.
    pieces = if me["cap"] >= @room and found(me, ladder) == nil, do: above(me, ladder), else: []

    Enum.find_value(pieces, fn {item, level} ->
      seller =
        me["level"] >= level && Enum.find(Guide.sellers(item, here), &(&1.distance < @within))

      if seller && seller.price <= money, do: %{item: item, npc: seller.npc, price: seller.price}
    end)
  end

  # What is better than what it wears, the best first.
  defp above(me, ladder) do
    case Enum.find_index(ladder, fn {name, _} -> name in me["worn"] end) do
      nil -> []
      worn -> ladder |> Enum.drop(worn + 1) |> Enum.reverse()
    end
  end

  # The bow or the wand is in the bag, and comes back.
  defp armed_for_now?(me), do: Club.held?(me) or Spear.held?(me)

  @doc "What can be improved for a vocation: places on the body, each with its ladder."
  def places(vocation) do
    cond do
      vocation =~ ~r/druid/i -> [{"left_hand", @rods}]
      vocation =~ ~r/sorcerer/i -> [{"left_hand", @wands}]
      vocation =~ ~r/knight|paladin/i -> [{"armor", @armor}, {"head", @head}, {"legs", @legs}]
      true -> []
    end
  end

  defp improve(name, {place, ladder}) do
    with nil <- Process.get({__MODULE__, place}),
         %{item: item, npc: npc, price: price} <- better(Body.look_in_bags(name), ladder),
         true <- room?(name),
         :ok <- Shop.buy(name, npc, item, 1) do
      on? = put_on(name, place, item)
      Logger.info("[players] #{name} bought #{item} for #{price}#{unless on?, do: " and cannot put it on"}")
      {:cont, :ok}
    else
      {:error, reason} when reason in [:blocked, :no_way] -> {:halt, {:error, reason}}
      _ -> {:cont, :ok}
    end
  end

  # Nobody sells to a full bag.
  defp room?(name) do
    if Tidy.full?(Body.look_in_bags(name)), do: Hunt.make_room(name)
    not Tidy.full?(Body.look_in_bags(name))
  end

  # What it takes off goes to the bag before what it puts on has left it.
  defp put_on(name, place, item) do
    if Tidy.full?(Body.look_in_bags(name)), do: Hunt.make_room(name, [item])

    with %{id: id} <- Enum.find(Body.look_in_bags(name)["carried"], &(&1.name == item)),
         do: Acts.act(name, "move", %{item: %{id: id}, to: %{slot: place}, count: 1})

    on? = item in Body.look_in_bags(name)["worn"]
    # Sold and bought again on every trip to town otherwise.
    if not on?, do: Process.put({__MODULE__, place}, :refused)
    on?
  end
end
