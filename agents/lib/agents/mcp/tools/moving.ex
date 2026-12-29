defmodule Agents.Mcp.Tools.Moving do
  @moduledoc "Going somewhere, following somebody, and stopping."
  import Agents.Mcp.{Hands, Play, Schema}
  alias Agents.{Acts, Guide, Senses, Spot}
  alias Agents.Mcp.Soul

  def all do
    [
      tool(
        "walk_to",
        "Walks anywhere in the world, across cities and floors: stairs, ladders, rope spots, doors and boats are handled. Give coordinates, or a town, NPC, player or monster name. Returns when it arrives, so a long trip can take minutes.",
        place() ++
          [
            town: optional(text(), "temple of this town"),
            npc: optional(text(), "walk up to this NPC, wherever they are"),
            creature: optional(reference(), "walk up to a creature in view, or to a party member anywhere"),
            reach: optional(whole(minimum: 0, maximum: 8), "stop this many tiles away"),
            use_boats: default(flag(), true)
          ],
        &walk_to/2
      ),
      tool(
        "follow",
        "Keeps following a creature in view until another movement order.",
        [creature: reference()],
        &follow/2
      ),
      tool("stop", "Stops walking, attacking and following.", [], &stop/2)
    ]
  end

  defp walk_to(play, arguments) do
    {goal, usual} = goal(play, arguments)
    trip = walk!(play, goal, reach: arguments[:reach] || usual, boats: arguments.use_boats)
    me = me(play)
    trip ++ [position: me["pos"], where: Guide.describe(Spot.at(me["pos"])), health: health(me)]
  end

  # Where to, and how close is close enough when nobody says.
  defp goal(play, %{creature: wanted} = arguments) do
    find_friend(play, wanted, arguments.use_boats)
    %{"id" => id} = creature(me(play), wanted)
    {fn -> with %{} = there <- Senses.creature(me(play), id), do: Spot.at(there) end, 1}
  end

  defp goal(play, %{npc: npc}) when npc != "", do: {npc_spot(play, npc), 2}

  defp goal(_, %{town: name}) when name != "" do
    atlas = Atlas.shared()

    case Atlas.town(atlas, name) do
      nil -> refuse("unknown town; the towns are #{Enum.map_join(atlas.towns, ", ", & &1.name)}")
      town -> {town.temple, 2}
    end
  end

  defp goal(_, arguments), do: {spot(arguments) || refuse("say where to go: x, y and z, or a town, npc or creature"), 0}

  # Party members can be found from anywhere.
  defp find_friend(play, wanted, boats?) do
    text = wanted |> to_string() |> String.downcase()
    seen? = &(&1["id"] == as_id(wanted) or String.contains?(String.downcase(&1["name"]), text))

    unless Enum.any?(me(play)["creatures"], seen?) do
      party = order!(play, "party", %{action: "status"})
      leader = %{"name" => party["leader"], "pos" => party["leaderPos"]}
      friends = Enum.filter((party["members"] || []) ++ [leader], &(&1["name"] && &1["pos"]))
      friend = Enum.find(friends, &(String.downcase(&1["name"]) == text))
      if friend, do: walk!(play, Spot.at(friend["pos"]), reach: 4, boats: boats?)
    end
  end

  # To follow is to walk, so it takes its turn: the world would leave the way of a walk for it,
  # and that walk would seem blocked by nothing. A routine that keeps asking is told to wait
  # instead of failing, and the walk goes on.
  defp follow(play, %{creature: wanted}) do
    creature = creature(me(play), wanted)
    walker = Soul.walker(play.name)

    if play.owner != "agent" and walker not in [nil, play.owner] do
      [following: nil, waiting: "#{walker} is walking the character right now"]
    else
      order = fn -> ok!(Acts.act(play.name, "follow", %{creature: creature["id"]})) end
      if turn!(play, order) == :over, do: refuse("another order came first")
      [following: creature["name"]]
    end
  end

  defp stop(play, _) do
    Soul.stop_walk(play.name)
    ok!(Acts.stop(play.name))
    [stopped: true]
  end
end
