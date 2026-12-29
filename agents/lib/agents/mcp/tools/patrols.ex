defmodule Agents.Mcp.Tools.Patrols do
  @moduledoc "Building blocks for routines, which no agent sees."
  import Agents.Mcp.{Hands, Play, Schema}
  alias Agents.{Guide, Spot}
  alias Agents.Mcp.Refused

  @most_places 40

  def all do
    at = [x: whole(), y: whole(), z: whole()]
    prey = [monsters: optional(list(text()))]

    [
      tool(
        "patrol_points",
        "Reachable monster spawns around a place, in walking order.",
        at ++ [radius: default(whole(minimum: 2, maximum: 60), 16)] ++ prey,
        [read_only: true],
        &points/2
      ),
      tool(
        "patrol_to",
        "Walks to a place but stops as soon as a wanted monster is close.",
        at ++
          prey ++ [sight: default(whole(minimum: 1, maximum: 8), 6), ignore: default(list(number()), [])],
        &patrol/2
      )
    ]
  end

  defp points(_, arguments) do
    here = spot(arguments)
    radius = arguments.radius
    wanted? = if(names = names(arguments), do: &(String.downcase(&1) in names), else: &(Guide.threat(&1) > 0))

    here
    |> Guide.spawns(radius)
    |> Enum.filter(fn {name, _} -> wanted?.(name) end)
    |> Enum.reduce([], fn {_, at}, left ->
      if Enum.any?(left, &(Spot.distance(&1, at) < 5)), do: left, else: left ++ [at]
    end)
    |> tour(here, radius * 5, [])
    |> Enum.map(&Spot.json/1)
  end

  defp tour(left, _, _, tour) when left == [] or length(tour) == @most_places, do: Enum.reverse(tour)

  defp tour(left, here, longest, tour) do
    [next | left] = Enum.sort_by(left, &Spot.distance(&1, here))

    # Same floor and close by, but behind a wall? Then it is another cave.
    case Guide.route(here, next, reach: 2, limit: 20_000) do
      %{steps: steps} when steps <= longest -> tour(left, next, longest, [next | tour])
      _ -> tour(left, here, longest, tour)
    end
  end

  defp patrol(play, arguments) do
    names = names(arguments)

    spotted = fn me ->
      Enum.find(enemies(me), fn one ->
        one["distance"] <= arguments.sight and one["id"] not in arguments.ignore and
          (names == nil or String.downcase(one["name"]) in names)
      end)
    end

    if one = spotted.(me(play)) do
      [arrived: false, spotted: one["id"]]
    else
      try do
        walk!(play, spot(arguments), reach: 1, until: &(spotted.(&1) != nil and Process.put(:spotted, true) == nil))
        [arrived: true]
      rescue
        refused in Refused ->
          if Process.delete(:spotted) == nil or over?(play), do: reraise(refused, __STACKTRACE__)
          [arrived: false, spotted: spotted.(me(play))["id"]]
      end
    end
  end

  defp names(arguments), do: arguments[:monsters] && Enum.map(arguments.monsters, &String.downcase/1)
end
