defmodule Agents.Walk do
  @moduledoc """
  Walks a character across the world: along the ways of the atlas, up ladders and
  through doors, by boat, and through whoever stands in the way. It runs in the process
  that asks and ends with it.
  """
  require Logger
  alias Agents.{Acts, Arms, Body, Clock, Guide, Senses, Spot, Way}

  @patience 15 * 60_000
  # The world takes so many steps at once.
  @slice 100
  # How long somebody who stepped back leaves the way to the other.
  @let_pass 2_500

  @doc """
  Walks to a place, or to wherever a function says: `:ok`, or `{:error, reason}`, with
  `:no_way` and `:blocked` among the reasons. Options:

    * `reach` - how close is close enough (0)
    * `until` - a function of the character; when it answers true, that is `:halted`
    * `boats` - whether it may pay for a passage (true)
    * `timeout` - after how many milliseconds to give up (a quarter of an hour)
    * `fleeing` - goes on trying beside monsters that nothing it has hurts (false)
    * `leg` - a function that hears of each leg walked, with the places where it began and ended
  """
  def to(name, goal, options \\ []) do
    goal = if is_function(goal), do: goal, else: fn -> goal end

    trip = %{
      name: name,
      goal: goal,
      reach: Keyword.get(options, :reach, 0),
      until: Keyword.get(options, :until, fn _ -> false end),
      boats: Keyword.get(options, :boats, true),
      over: Clock.now() + Keyword.get(options, :timeout, @patience),
      leg: Keyword.get(options, :leg),
      fleeing: Keyword.get(options, :fleeing, false),
      # What is left of the way that was planned.
      way: nil,
      closest: nil,
      setbacks: 0
    }

    Body.walking(name)
    if not Body.see(name)["searched"], do: Body.look_in_bags(name)
    result = catch_throw(fn -> go(trip) end)
    halt(name, result)
    Body.rest(name)
    result
  end

  defp catch_throw(walk) do
    walk.()
  catch
    {:over, result} -> result
  end

  defp over(result), do: throw({:over, result})

  # The world goes on with the steps it has, and refuses a walk without any. That it
  # walks may not be known yet when it is stopped on the way.
  defp halt(name, result) do
    if result == :halted or match?(%{"walking" => true}, Body.state(name)), do: Acts.stop(name)
  end

  # Where it stands, unless there is a reason not to go on.
  defp check(trip) do
    me = Body.see(trip.name)
    if trip.until.(me), do: over(:halted)
    if Clock.now() > trip.over, do: over({:error, "the walk took too long"})
    me
  end

  defp go(trip) do
    me = check(trip)
    goal = trip.goal.() || over({:error, "lost sight of the destination"})
    here = Spot.at(me["pos"])

    if Spot.distance(here, goal) <= trip.reach do
      :ok
    else
      way = way(me, here, goal, trip) || over({:error, :no_way})
      # The search may have taken a while.
      check(trip)
      trip = progress(trip, Way.left(way), here)
      go(follow(way.legs, goal, %{trip | way: way}))
    end
  end

  # What is left of the last one, or a new one, and past whoever stands on it.
  defp way(me, here, goal, trip) do
    occupied = MapSet.new(me["creatures"], &Spot.at/1)
    me = if trip.boats, do: me, else: %{me | "gold" => 0, "bank" => 0}
    onto = &Way.onto(&1, me, here, occupied, trip.reach)

    (Way.holds?(trip.way, me, goal) && onto.(trip.way)) ||
      with %Way{} = way <- Way.plan(me, here, goal, trip.reach), do: onto.(way)
  end

  defp progress(trip, cost, here) do
    cond do
      trip.closest == nil or cost < trip.closest - 50 -> %{trip | closest: cost, setbacks: 0}
      trip.setbacks == 8 -> blocked(trip, here)
      true -> %{trip | setbacks: trip.setbacks + 1}
    end
  end

  defp blocked(trip, {x, y, z}) do
    Logger.info("[players] #{trip.name}: the way is blocked near #{x},#{y},#{z}")
    over({:error, :blocked})
  end

  # Until the end, or until something stops it: the trip after it.
  defp follow([], _, trip), do: %{trip | way: nil}

  defp follow([leg | rest], goal, trip) do
    cond do
      walk_and_tell(leg, trip) ->
        if leg.link, do: Body.passed(trip.name, leg.link.at)
        # Who is followed may have moved.
        if trip.goal.() == goal, do: follow(rest, goal, trip), else: %{trip | way: nil}

      # The other way may well be longer.
      stumbled?(leg.link, trip.name) ->
        %{trip | way: nil, closest: nil, setbacks: 0}

      true ->
        clear_way(trip, leg)
        %{trip | way: %{trip.way | legs: [leg | rest]}}
    end
  end

  defp walk_and_tell(leg, %{leg: nil} = trip), do: walk(leg, trip)

  defp walk_and_tell(leg, trip) do
    here = fn -> Spot.at(Body.see(trip.name)["pos"]) end
    from = here.()
    walked? = walk(leg, trip)
    trip.leg.(%{leg | link: walked? && leg.link}, from, here.())
    walked?
  end

  # The map promises some passages that the game refuses, such as a hole behind a wall:
  # true when it failed often enough right at one where nobody stands.
  defp stumbled?(link, _) when link == nil or link.kind == :npc, do: false

  defp stumbled?(link, name) do
    me = Body.see(name)

    Spot.distance(Spot.at(me["pos"]), link.at) <= 1 and not Enum.any?(me["creatures"], &(Spot.at(&1) == link.at)) and
      Body.stumbled(name, link.at)
  end

  # False when something stopped the character before the end of the leg.
  defp walk(leg, trip) do
    stepping? = leg.link != nil and leg.link.kind in [:step, :teleport]

    walked? =
      leg.directions == [] or
        steps(Way.places(leg), List.to_tuple(leg.directions), stepping? && leg.link, trip, 0, 0, Clock.now())

    if walked? and leg.door do
      # An open door has another number, and then there is nothing to do.
      Body.order(trip.name, "use", %{item: Map.put(Spot.json(leg.door), :id, Guide.door(leg.door))})
      Process.sleep(350)
    end

    cond do
      !walked? -> false
      leg.link == nil or stepping? -> true
      true -> take(leg.link, trip.name)
    end
  end

  # `at` counts the tiles behind it, `sent` the steps already ordered.
  defp steps(tiles, directions, link, trip, at, sent, moved_at) do
    me = check(trip)
    here = Spot.at(me["pos"])
    last = tuple_size(directions)
    ahead = tiles |> Enum.drop(at) |> Enum.find_index(&(&1 == here))

    cond do
      link && (here == link.to or elem(here, 2) != elem(hd(tiles), 2)) ->
        here == link.to

      # Pushed aside, or a portal we did not expect.
      ahead == nil and here not in tiles ->
        false

      !link and here == List.last(tiles) ->
        true

      true ->
        {at, moved_at} = if ahead in [nil, 0], do: {at, moved_at}, else: {at + ahead, Clock.now()}

        {sent, moved_at} =
          if at >= sent and at < last do
            slice = for step <- at..(min(at + @slice, last) - 1), do: elem(directions, step)
            with {:error, reason} <- Body.order(trip.name, "walk", %{dirs: slice}), do: over({:error, reason})
            {at + length(slice), Clock.now()}
          else
            {sent, moved_at}
          end

        if Clock.now() - moved_at > if(me["walking"], do: 3_500, else: 1_100) do
          false
        else
          Body.next_update(trip.name)
          steps(tiles, directions, link, trip, at, sent, moved_at)
        end
    end
  end

  @doc "Climbs, digs or sails from right beside it. False when nothing happened."
  def take(link, name) do
    me = Body.see(name)
    from = Spot.at(me["pos"])
    spot = Map.put(Spot.json(link.at), :id, link.item)
    use_on = fn tool -> Body.order(name, "useOn", %{item: %{id: tool}, target: spot}) end

    case link.kind do
      :rope -> use_on.(Guide.tool(me, :rope))
      # An open hole has another number: then it is enough to step into it.
      :shovel -> with {:error, _} <- use_on.(Guide.tool(me, :shovel)), do: step(name, from, link.at)
      :npc -> Acts.converse(name, ["hi", link.keyword, "yes"], link.npc)
      _ -> Body.order(name, "use", %{item: spot})
    end

    moved?(name, from, 12)
  end

  defp moved?(name, from, patience) do
    if Spot.at(Body.see(name)["pos"]) == from and patience > 0 do
      Body.next_update(name, 400)
      moved?(name, from, patience - 1)
    else
      patience > 0
    end
  end

  defp step(name, {x, y, _}, {to_x, to_y, _}) do
    direction = Enum.find(0..7, &(Atlas.Route.move(&1) == {to_x - x, to_y - y}))
    if direction, do: Body.order(name, "walk", %{dirs: [direction]})
  end

  # Something is in the way: kills it if it is a monster, otherwise lets it pass.
  defp clear_way(trip, leg) do
    me = load(trip.name, Body.see(trip.name))
    foes = for foe <- Senses.enemies(me), foe["distance"] <= 1, do: foe
    # The tame ones mostly step aside, but one that lies in a doorway may stay for good.
    foe = Enum.find(foes, &(!Arms.helpless?(me, &1["name"]))) || (foes == [] && trip.setbacks >= 3 && tame(me))

    cond do
      foe -> fight(trip, foe["id"], 100)
      # Nothing hurts those beside it: that is for whoever sent it here to know, unless it
      # is on the run from them.
      foes != [] and not trip.fleeing -> blocked(trip, Spot.at(me["pos"]))
      true -> back_off(trip, me, leg) || Process.sleep(400 + :rand.uniform(500))
    end
  end

  # Two who meet in a passage one tile wide would stand there for ever: one goes back to
  # where the other gets past. Both know who by their names, and when that one cannot, or
  # does not know the rule, the other goes.
  defp back_off(trip, me, leg) do
    here = Spot.at(me["pos"])
    others = for one <- me["creatures"], one["kind"] == "player", do: {Spot.at(one), one["name"]}
    met = Enum.find(others, fn {at, _} -> Spot.distance(at, here) == 1 and at in Way.places(leg) end)

    with {_, other} <- met,
         true <- if(trip.name > other, do: trip.setbacks in 2..4, else: trip.setbacks >= 5),
         [_ | _] = steps <- Guide.aside(here, Enum.map(me["creatures"], &Spot.at/1)) do
      walk(%{leg | from: here, directions: steps, link: nil, door: nil}, trip)
      Process.sleep(@let_pass)
      true
    else
      _ -> false
    end
  end

  # A bow only takes what is in the quiver, and what is bought lands in the bag.
  defp load(name, %{"quiver" => 0} = me) do
    kind = Arms.ammunition(me)

    case kind && Enum.find(me["carried"], &(&1.name == kind)) do
      %{id: id, count: count} ->
        Acts.act(name, "move", %{item: %{id: id}, to: %{slot: "right_hand"}, count: min(count, 100)})
        Body.look_in_bags(name)

      nil ->
        me
    end
  end

  defp load(_, me), do: me

  defp tame(me) do
    here = Spot.at(me["pos"])

    Enum.find(
      me["creatures"],
      &(&1["kind"] == "monster" and !&1["master"] and Spot.distance(Spot.at(&1), here) <= 1)
    )
  end

  defp fight(_, _, 0), do: :ok

  defp fight(trip, id, patience) do
    me = check(trip)
    foe = Senses.creature(me, id)

    if foe && Spot.distance(Spot.at(foe), Spot.at(me["pos"])) <= 2 do
      if patience == 100 or !me["target"], do: Body.order(trip.name, "attack", %{creature: id})
      Body.next_update(trip.name)
      fight(trip, id, patience - 1)
    end
  end
end
