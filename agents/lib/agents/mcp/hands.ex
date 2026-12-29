defmodule Agents.Mcp.Hands do
  @moduledoc "How the tools find what an agent names, and walk there."
  import Agents.Mcp.Play
  alias Agents.{Acts, Body, Guide, Senses, Spot, Walk}
  alias Agents.Mcp.Soul

  @ropes [3003, 646, 9594, 9596, 9598]
  @shovels [3457, 5710, 9594, 9596, 9598]

  def ropes, do: @ropes
  def shovels, do: @shovels

  # ---- creatures

  @doc "Somebody in view, by number or by name, the nearest first."
  def creature(me, wanted, kinds \\ ["player", "npc", "monster"]) do
    here = Spot.at(me["pos"])
    near = me["creatures"] |> Enum.filter(&(&1["kind"] in kinds)) |> Enum.sort_by(&Spot.distance(Spot.at(&1), here))
    text = wanted |> to_string() |> String.downcase()
    name = &String.downcase(&1["name"])

    Enum.find(near, &(&1["id"] == as_id(wanted))) || Enum.find(near, &(name.(&1) == text)) ||
      Enum.find(near, &String.contains?(name.(&1), text)) || refuse(~s(you do not see "#{wanted}" here))
  end

  @doc "The number somebody wrote, as a number or as text, or nil."
  def as_id(wanted) when is_number(wanted), do: wanted

  def as_id(wanted) do
    case Integer.parse(wanted) do
      {number, ""} -> number
      _ -> nil
    end
  end

  @doc "The NPC meant by a name or a part of it, unless the one of exactly that name lives elsewhere."
  def npc_in_view(me, npc) do
    wanted = String.downcase(npc)

    near =
      Enum.filter(me["creatures"], &(&1["kind"] == "npc" and String.contains?(String.downcase(&1["name"]), wanted)))

    case Enum.find(near, List.first(near), &Guide.called?(&1["name"], npc)) do
      nil -> nil
      one -> if Guide.called?(one["name"], npc) or not known?(me, npc), do: one
    end
  end

  defp known?(me, npc), do: npc |> Guide.people(Spot.at(me["pos"])) |> Enum.any?(&Guide.called?(&1.name, npc))

  def away(me, creature), do: Spot.distance(Spot.at(creature), Spot.at(me["pos"]))

  # ---- things

  @doc "The number of something it carries, after a look into the bags."
  def carried!(play, wanted) do
    have = Body.look_in_bags(play.name)["carried"]
    text = wanted |> to_string() |> String.downcase()

    Enum.find(Guide.item_ids(wanted), fn id -> Enum.any?(have, &(&1.id == id)) end) ||
      Enum.find_value(have, &(String.contains?(&1.name, text) && &1.id)) || refuse(~s(you do not carry "#{wanted}"))
  end

  def carries_one?(me, ids), do: Enum.any?(ids, &(Acts.count(me, &1) > 0))

  @doc "The place in the arguments when all of it is there, or nil."
  def spot(arguments, names \\ [:x, :y, :z]) do
    case Enum.map(names, &arguments[&1]) do
      [x, y, z] when x != nil and y != nil and z != nil -> {x, y, z}
      _ -> nil
    end
  end

  def health(me), do: "#{me["hp"]}/#{me["maxHp"]}"
  def mana(me), do: "#{me["mana"]}/#{me["maxMana"]}"

  # ---- walking

  @doc """
  Walks to a place or to wherever a function says, and tells of the trip. Raises when it
  does not get there. `options` are those of `Agents.Walk.to/3`; its `until` may end the
  walk, too.
  """
  def walk!(play, goal, options \\ []) do
    began = System.monotonic_time(:millisecond)
    trip = make_ref()
    Process.put(trip, {0, []})

    leg = fn leg, {ax, ay, _}, {bx, by, _} ->
      {steps, boats} = Process.get(trip)
      boats = if match?(%{kind: :npc}, leg.link), do: boats ++ ["#{leg.link.npc} to #{leg.link.keyword}"], else: boats
      Process.put(trip, {steps + abs(ax - bx) + abs(ay - by), boats})
    end

    halt? = Keyword.get(options, :until, fn _ -> false end)
    until = fn me -> over?(play) or not Soul.turn?(play.name) or halt?.(me) end
    options = Keyword.merge(options, leg: leg, until: until)

    result =
      turn!(play, fn ->
        try do
          Walk.to(play.name, goal, options)
        after
          Body.rest(play.name)
        end
      end)

    {steps, boats} = Process.delete(trip)

    case result do
      :ok ->
        took = System.monotonic_time(:millisecond) - began
        [arrived: true, steps: steps, seconds: round(took / 1000), boats: boats]

      over when over in [:halted, :over] ->
        refuse(if over?(play), do: "stopped", else: "the walk was interrupted by another order")

      {:error, :blocked} ->
        refuse("the way is blocked near #{written(Spot.at(me(play)["pos"]))}")

      {:error, :no_way} ->
        refuse(why_not(me(play), if(is_function(goal), do: goal.(), else: goal), options))

      {:error, reason} ->
        refuse(reason)
    end
  end

  @doc "What `move` answers, once whoever walks the character has stopped; `:over` when another order came first."
  def turn!(play, move) do
    case Soul.take_turn(play.name, play.owner) do
      :ok ->
        try do
          move.()
        after
          Soul.end_turn(play.name)
        end

      :over ->
        :over

      {:taken, owner} ->
        refuse("#{owner} is walking the character right now: stop that routine first")
    end
  end

  @doc "Goes next to something on the map, unless it is there already."
  def beside!(play, at) do
    if Spot.distance(at, Spot.at(me(play)["pos"])) > 1, do: walk!(play, at, reach: 1)
  end

  def written({x, y, z}), do: "#{x},#{y},#{z}"

  defp why_not(_, nil, _), do: "lost sight of the destination"

  defp why_not(me, goal, options) do
    from = Spot.at(me["pos"])
    gold = if Keyword.get(options, :boats, true), do: me["gold"] + me["bank"], else: 0

    case Guide.route(from, goal, reach: Keyword.get(options, :reach, 0), gold: 1_000_000) do
      nil ->
        "there is no known way to #{written(goal)} (#{Guide.describe(goal)}); it may be behind a quest door, a house or a wall"

      route ->
        needs? = fn kind, tools ->
          !carries_one?(me, tools) and Enum.any?(route.legs, &match?(%{kind: ^kind}, &1.link))
        end

        missing =
          [
            route.fares > gold && "#{route.fares} gold for the boats (#{Enum.join(route.boats, "; ")})",
            needs?.(:rope, @ropes) && "a rope",
            needs?.(:shovel, @shovels) && "a shovel"
          ]
          |> Enum.filter(& &1)

        "you cannot get to #{Guide.describe(goal)} yet: you need #{if missing == [], do: "another way", else: Enum.join(missing, " and ")}"
    end
  end

  # ---- people who stay in one place, more or less

  @doc "Where an NPC is: the live one once it is in view, and before that its usual place."
  def npc_spot(play, npc) do
    me = me(play)
    known = npc |> Guide.people(Spot.at(me["pos"])) |> List.first()
    wanted = if known, do: known.name, else: npc
    if !known and !npc_in_view(me, wanted), do: refuse(~s(nobody called "#{npc}" has a known place; try find_place))
    settled = make_ref()

    fn ->
      before = Process.get(settled)

      case npc_in_view(me(play), wanted) do
        nil ->
          before || known.at

        # Small strolls do not matter: the plan holds unless the NPC really moved.
        there ->
          at = if before && Spot.distance(before, Spot.at(there)) <= 1, do: before, else: Spot.at(there)
          Process.put(settled, at)
          at
      end
    end
  end

  @doc "Goes to talk to an NPC: two steps away is close enough, across a counter it may take three."
  def walk_up!(play, npc) do
    walk!(play, npc_spot(play, npc), reach: 2)
  rescue
    refused in Agents.Mcp.Refused ->
      if over?(play) or not (refused.message =~ ~r/no known way|is blocked/), do: reraise(refused, __STACKTRACE__)
      walk!(play, npc_spot(play, npc), reach: 3)
  end

  @doc "Says each line to an NPC: `[you: _, replies: _]` for each."
  def converse(play, lines, npc) do
    for {line, replies} <- Enum.zip(lines, Acts.converse(play.name, lines, npc)), do: [you: line, replies: replies]
  end

  @doc "Monsters that would fight back, nearest first."
  defdelegate enemies(me), to: Senses
end
