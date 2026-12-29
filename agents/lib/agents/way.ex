defmodule Agents.Way do
  @moduledoc """
  The way somebody walks, kept until the end: a long one takes the better part of a second
  to find, and something stands on it every few steps. What is found anew is only the short
  way back onto it.
  """
  alias Agents.{Guide, Spot}

  defstruct [:goal, :tools, legs: []]

  # Whoever is further away from it than this has left it.
  @aside 10
  # As the atlas counts them.
  @straight 10
  @diagonal 25
  @door 15
  @use 30
  @boat 400

  @doc "The whole way, whoever stands on it, or nil."
  def plan(me, from, goal, reach) do
    find = &Guide.route(from, goal, [reach: reach] ++ Guide.means(&1))

    # The only way there is: maybe it lets the character through this time.
    route = find.(me) || (Enum.any?(me["closed"]) && find.(%{me | "closed" => []}))
    if route, do: %__MODULE__{goal: goal, tools: tools(me), legs: route.legs}
  end

  @doc """
  Whether what is left of it still leads there: not to another goal, for another set of
  tools, through a passage that closed, or by a boat there is no money for any more.
  """
  def holds?(nil, _, _), do: false
  def holds?(%{legs: []}, _, _), do: false

  def holds?(way, me, goal) do
    gold = me["gold"] + me["bank"]

    way.goal == goal and way.tools == tools(me) and
      Enum.all?(links(way.legs), &(&1.at not in me["closed"] and (&1.kind != :npc or &1.cost <= gold)))
  end

  defp tools(me), do: {Guide.tool(me, :rope) != nil, Guide.tool(me, :shovel) != nil}
  defp links(legs), do: for(%{link: link} when link != nil <- legs, do: link)

  @doc """
  The way from here on: back onto it from beside it, and around whoever stands on it, until
  right behind the last of them. With no way around them it goes straight on, and whoever
  walks has to wait or fight. Nil when it is out of reach.
  """
  def onto(way, me, from, occupied, reach) do
    with {on?, [next | _] = ahead} <- way.legs |> tiles() |> ahead(from) do
      near = &Guide.nearby(from, &1, [occupied: occupied, reach: &2] ++ Keyword.put(Guide.means(me), :gold, &3))

      legs =
        case behind(ahead, on?, way.goal, occupied) do
          nil when on? -> cut(way.legs, next)
          nil -> join(near, way.legs, next, next)
          # Somebody on the very last tile: any other one within reach of the goal will do.
          :end -> with %{legs: legs} <- near.(way.goal, reach, fare(way.legs, next, List.last(ahead))), do: legs
          behind -> join(near, way.legs, next, behind)
        end

      cond do
        legs != nil -> %{way | legs: legs}
        on? -> %{way | legs: cut(way.legs, next)}
        true -> nil
      end
    end
  end

  @doc "What is left of it, as the atlas counts: a step is 10."
  def left(way) do
    Enum.sum_by(way.legs, fn leg ->
      steps = Enum.sum_by(leg.directions, &if(&1 < 4, do: @straight, else: @diagonal))
      steps + if(leg.door, do: @door, else: 0) + link(leg.link)
    end)
  end

  defp link(nil), do: 0
  defp link(%{kind: :npc}), do: @boat
  defp link(%{kind: kind}) when kind in [:step, :teleport], do: 0
  defp link(_), do: @use

  # ---- its tiles, as `{place, leg, steps into the leg, whether one can stand there}`

  defp tiles(legs) do
    [nil | legs]
    |> Enum.zip(legs)
    |> Enum.with_index()
    |> Enum.flat_map(fn {{before, leg}, number} ->
      last = length(leg.directions)
      # What is stepped on takes the character away.
      away? = leg.link != nil and leg.link.kind in [:step, :teleport]
      all = for {at, step} <- Enum.with_index(places(leg)), do: {at, number, step, !(away? and step == last)}
      # A leg that only ended at a door goes on from the same tile.
      if before && before.link == nil, do: tl(all), else: all
    end)
  end

  @doc "The tiles of a leg, the first one included."
  def places(leg) do
    [
      leg.from
      | Enum.scan(leg.directions, leg.from, fn direction, {x, y, z} ->
          {dx, dy} = Atlas.Route.move(direction)
          {x + dx, y + dy, z}
        end)
    ]
  end

  # The tiles from here on, and whether it stands on the first of them. Nil far away.
  defp ahead(tiles, from) do
    numbered = for {{at, _, _, true}, number} <- Enum.with_index(tiles), do: {Spot.distance(at, from), -number}

    case Enum.min(numbered, fn -> nil end) do
      {far, number} when far <= @aside -> {far == 0, Enum.drop(tiles, -number)}
      _ -> nil
    end
  end

  # The first tile to stand on after the last person ahead, `:end`, or nil without anybody.
  # Whoever stands on the goal itself is no obstacle.
  defp behind(ahead, on?, goal, occupied) do
    ahead = if on?, do: tl(ahead), else: ahead
    in_the_way? = fn {at, _, _, _} -> at in occupied and at != goal end
    free = ahead |> Enum.reverse() |> Enum.take_while(&(not in_the_way?.(&1)))

    if length(free) < length(ahead),
      do: free |> Enum.reverse() |> Enum.find(:end, &elem(&1, 3))
  end

  defp join(near, legs, next, {at, _, _, _} = there) do
    with %{legs: found} <- near.(at, 0, fare(legs, next, there)), do: found ++ cut(legs, there)
  end

  # The boats that are left out of it are the only ones worth asking for on a short way.
  defp fare(legs, {_, from, _, _}, {_, to, _, _}),
    do: legs |> Enum.slice(from..to) |> links() |> Enum.map(& &1.cost) |> Enum.max(fn -> 0 end)

  defp cut(legs, {at, number, step, _}) do
    [leg | rest] = Enum.drop(legs, number)
    [%{leg | from: at, directions: Enum.drop(leg.directions, step)} | rest]
  end
end
