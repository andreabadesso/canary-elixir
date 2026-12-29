defmodule Atlas.Route do
  @moduledoc """
  The way from one place to another: A* over every floor at once. Stairs, tools and
  boats are ways like any other, so one search answers "from this cave to that city".

  A search runs in the process that asks and keeps its notes in memory of its own,
  a block of the map at a time. Others are not held up: the scheduler takes turns.
  """
  import Bitwise
  import Atlas.Grid, only: [block: 1, within: 1]
  alias Atlas.{Grid, Link, Queue}

  defstruct legs: [], steps: 0, cost: 0, fares: 0, boats: [], path: []

  @straight 10
  @diagonal 25
  @door 15
  @avoid 300
  @use 30
  @boat 400

  # As the server numbers them: N, E, S, W, SW, SE, NW, NE.
  @moves [{0, -1}, {1, 0}, {0, 1}, {-1, 0}, {-1, 1}, {1, 1}, {-1, -1}, {1, -1}]
  @deltas @moves |> Enum.map(fn {dx, dy} -> dy * 4096 + dx end) |> List.to_tuple()
  # What brought a search to a tile: one of the eight steps, a link, or nothing at all.
  @by_link 8
  @start 9

  @doc "The step of a direction, as `{dx, dy}`."
  def move(direction), do: Enum.at(@moves, direction)

  @doc """
  Finds a way, or answers nil. Options:

    * `reach` - stop this many tiles away from the goal (0)
    * `occupied` - a `MapSet` of positions somebody stands on right now
    * `gold` - money for boats; without any, everything is walked (0)
    * `rope`, `shovel` - whether the traveller has them (true)
    * `quests` - false leaves out captains who ask for a quest done before (true)
    * `closed` - where links begin that turned out to let nobody through
    * `limit` - how many tiles to look at before giving up (3,000,000)
  """
  def find(%Atlas{grid: grid} = atlas, from, goal, options \\ []) do
    reach = Keyword.get(options, :reach, 0)
    start = Grid.id(grid, from)
    target = Grid.id(grid, goal)

    allowed = %{
      gold: Keyword.get(options, :gold, 0),
      rope: Keyword.get(options, :rope, true),
      shovel: Keyword.get(options, :shovel, true),
      quests: Keyword.get(options, :quests, true),
      closed: for(at <- Keyword.get(options, :closed, []), into: %{}, do: {Grid.id(grid, at), true})
    }

    cond do
      start < 0 or target < 0 -> nil
      near?(start, target, reach) -> %__MODULE__{path: [from]}
      not connected?(atlas, from, goal, reach, allowed) -> nil
      true -> search(atlas, start, target, reach, allowed, options)
    end
  end

  # ---- before searching: whether there can be a way at all

  # Asking for a place nothing leads to would otherwise search the whole world.
  defp connected?(atlas, from, goal, reach, allowed) do
    wanted = regions_around(atlas.grid, goal, reach)
    here = regions_around(atlas.grid, from, 1)
    spread(MapSet.to_list(here), here, wanted, exits(atlas, allowed.closed), allowed)
  end

  # Without what only the closed links lead to.
  defp exits(atlas, closed) when closed == %{}, do: atlas.exits

  defp exits(%{grid: grid} = atlas, closed) do
    ways = fn {kind, at, to, _, _} ->
      for from <- regions_around(grid, Grid.position(grid, at), 1),
          do: {from, Grid.region(grid, to), if(kind in [:rope, :shovel], do: kind, else: :open)}
    end

    {shut, open} =
      atlas.links
      |> Tuple.to_list()
      |> Enum.filter(fn {kind, at, to, _, _} -> kind != :npc and at >= 0 and to >= 0 end)
      |> Enum.split_with(&is_map_key(closed, elem(&1, 1)))

    lost = shut |> Enum.flat_map(ways) |> MapSet.new()
    there = MapSet.new(lost, &elem(&1, 1))
    left = for link <- open, Grid.region(grid, elem(link, 2)) in there, way <- ways.(link), into: MapSet.new(), do: way

    for {from, to, kind} <- MapSet.difference(lost, left), reduce: atlas.exits do
      exits -> Map.update(exits, from, [], &Enum.reject(&1, fn {there, how, _, _} -> {there, how} == {to, kind} end))
    end
  end

  defp spread([], _, _, _, _), do: false

  defp spread([here | rest], seen, wanted, exits, allowed) do
    if here in wanted do
      true
    else
      {rest, seen} =
        for {to, kind, cost, quest?} <- Map.get(exits, here, []),
            to not in seen,
            may?(kind, cost, quest?, allowed),
            reduce: {rest, seen} do
          {rest, seen} -> {[to | rest], MapSet.put(seen, to)}
        end

      spread(rest, seen, wanted, exits, allowed)
    end
  end

  defp may?(:rope, _, _, allowed), do: allowed.rope
  defp may?(:shovel, _, _, allowed), do: allowed.shovel
  defp may?(:npc, cost, quest?, allowed), do: cost <= allowed.gold and (allowed.quests or not quest?)
  defp may?(_, _, _, _), do: true

  @doc false
  def regions_around(grid, {x, y, z}, reach) do
    for dy <- -reach..reach,
        dx <- -reach..reach,
        region = Grid.region(grid, Grid.id(grid, {x + dx, y + dy, z})),
        region > 0,
        into: MapSet.new(),
        do: region
  end

  # ---- how far it still is, at least

  # Every captain worth asking, with the cheapest known way to finish from there,
  # ignoring walls. The goal itself is the first of the list, with nothing left to do.
  defp heads(atlas, target, allowed) do
    boats =
      for {at, links} <- atlas.boats,
          links = for(link <- links, fare?(elem(atlas.links, link), allowed), do: link),
          links != [],
          do: {at, links}

    rests =
      for _ <- 1..4, reduce: List.duplicate(nil, length(boats)) do
        rests -> improve(boats, boats, rests, [], atlas.links, target)
      end

    boats = for {{at, links}, rest} <- Enum.zip(boats, rests), rest != nil, do: {at, rest, links}
    points = [{target &&& 0xFFF, target >>> 12 &&& 0xFFF, 0} | for({at, rest, _} <- boats, do: point(at, rest))]
    {boats, worth(points)}
  end

  defp point(at, rest), do: {at &&& 0xFFF, at >>> 12 &&& 0xFFF, rest}
  defp fare?({_, _, _, _, {_, _, cost, quest}}, allowed), do: may?(:npc, cost, quest != nil, allowed)

  # Each boat in turn, already knowing what this round found for the ones before it.
  defp improve([], _, rests, done, _, _), do: Enum.reverse(done) ++ rests

  defp improve([{_, links} | more], all, [mine | rests], done, table, target) do
    known = Enum.reverse(done, [mine | rests])

    best =
      for link <- links, reduce: mine do
        best ->
          to = elem(elem(table, link), 2)

          rest =
            for {{at, _}, other} <- Enum.zip(all, known), other != nil, reduce: apart(to, target) do
              rest -> min(rest, apart(to, at) + other)
            end

          # nil is larger than any number.
          min(best, @boat + rest)
      end

    improve(more, all, rests, [best | done], table, target)
  end

  defp apart(a, b),
    do: @straight * (abs((a &&& 0xFFF) - (b &&& 0xFFF)) + abs((a >>> 12 &&& 0xFFF) - (b >>> 12 &&& 0xFFF)))

  # Whoever is never better than another point leaves the estimate as it is.
  defp worth(points) do
    points
    |> Enum.sort_by(&elem(&1, 2))
    |> Enum.reduce([], fn {x, y, rest} = point, kept ->
      if Enum.any?(kept, fn {kx, ky, other} -> other + @straight * (abs(x - kx) + abs(y - ky)) <= rest end),
        do: kept,
        else: [point | kept]
    end)
    |> Enum.reverse()
  end

  defp estimate(id, heads), do: estimate(heads, id &&& 0xFFF, id >>> 12 &&& 0xFFF, 1 <<< 40)
  defp estimate([], _, _, best), do: best

  defp estimate([{hx, hy, rest} | heads], x, y, best) do
    case rest + @straight * (abs(x - hx) + abs(y - hy)) do
      cost when cost < best -> estimate(heads, x, y, cost)
      _ -> estimate(heads, x, y, best)
    end
  end

  # ---- the search

  # What a tile's note says: its cost, what led there and whether it is settled.
  defmacrop note(cost, by), do: quote(do: unquote(cost) <<< 5 ||| unquote(by) <<< 1)

  defp search(%{grid: grid} = atlas, start, target, reach, allowed, options) do
    {boats, heads} = heads(atlas, target, allowed)

    harbours =
      for {at, _, links} <- boats, dy <- -2..2, dx <- -2..2, reduce: %{} do
        harbours -> Map.update(harbours, at + dy * 4096 + dx, links, &(&1 ++ links))
      end

    occupied =
      for position <- Keyword.get(options, :occupied, []), id = Grid.id(grid, position), id != target, into: %{} do
        {id, true}
      end

    fixed =
      {grid.blocks, grid.cells, atlas.links, atlas.link_at, heads, occupied, harbours, allowed}

    {notes, {ref, _}} = notes(%{}, block(start), fixed)
    :atomics.put(ref, within(start) + 1, note(0, @start))
    queue = Queue.push(Queue.new(), estimate(start, heads), start)

    case go({queue, notes, %{}}, target, reach, Keyword.get(options, :limit, 3_000_000), fixed) do
      nil -> nil
      {last, notes, jumps} -> assemble(atlas, last, notes, jumps)
    end
  end

  defp near?(a, b, reach) do
    a >>> 24 == b >>> 24 and abs((a &&& 0xFFF) - (b &&& 0xFFF)) <= reach and
      abs((a >>> 12 &&& 0xFFF) - (b >>> 12 &&& 0xFFF)) <= reach
  end

  defp go({queue, notes, jumps}, target, reach, left, fixed) do
    case Queue.pop(queue) do
      :empty ->
        nil

      {here, queue} ->
        {ref, base} = Map.fetch!(notes, block(here))
        within = within(here)
        note = :atomics.get(ref, within + 1)

        cond do
          (note &&& 1) == 1 ->
            go({queue, notes, jumps}, target, reach, left, fixed)

          near?(here, target, reach) ->
            {here, notes, jumps}

          left == 0 ->
            nil

          true ->
            :atomics.put(ref, within + 1, note ||| 1)
            state = around(here, ref, base, within, note >>> 5, {queue, notes, jumps}, fixed)
            go(state, target, reach, left - 1, fixed)
        end
    end
  end

  # Inside a block the eight neighbours are three pieces of the same binary.
  defp around(here, ref, base, within, cost, state, fixed)
       when (within &&& 31) > 0 and (within &&& 31) < 31 and within >= 32 and within < 992 do
    at = base + within - 33

    <<_::binary-size(at), nw, n, ne, _::binary-size(29), w, own, e, _::binary-size(29), sw, s, se, _::binary>> =
      elem(fixed, 1)

    state = inside(n, 0, here - 4096, ref, within - 31, cost, @straight, state, fixed)
    state = inside(e, 1, here + 1, ref, within + 2, cost, @straight, state, fixed)
    state = inside(s, 2, here + 4096, ref, within + 33, cost, @straight, state, fixed)
    state = inside(w, 3, here - 1, ref, within, cost, @straight, state, fixed)
    state = inside(sw, 4, here + 4095, ref, within + 32, cost, @diagonal, state, fixed)
    state = inside(se, 5, here + 4097, ref, within + 34, cost, @diagonal, state, fixed)
    state = inside(nw, 6, here - 4097, ref, within - 32, cost, @diagonal, state, fixed)
    state = inside(ne, 7, here - 4095, ref, within - 30, cost, @diagonal, state, fixed)
    if own < 8, do: state, else: standing(own, here, cost, state, fixed)
  end

  defp around(here, _, base, within, cost, state, fixed) do
    state = across(0, here, cost, @straight, state, fixed)
    state = across(1, here, cost, @straight, state, fixed)
    state = across(2, here, cost, @straight, state, fixed)
    state = across(3, here, cost, @straight, state, fixed)
    state = across(4, here, cost, @diagonal, state, fixed)
    state = across(5, here, cost, @diagonal, state, fixed)
    state = across(6, here, cost, @diagonal, state, fixed)
    state = across(7, here, cost, @diagonal, state, fixed)
    own = :binary.at(elem(fixed, 1), base + within)
    if own < 8, do: state, else: standing(own, here, cost, state, fixed)
  end

  defp inside(0, _, _, _, _, _, _, state, _), do: state

  defp inside(cell, way, next, ref, slot, cost, step, {queue, notes, jumps} = state, fixed) do
    if (cell &&& 8) == 0 and elem(fixed, 5) == %{} do
      case cell &&& 3 do
        0 ->
          state

        kind ->
          total = cost + step + extra(kind)
          note = :atomics.get(ref, slot)

          if note == 0 or ((note &&& 1) == 0 and total < note >>> 5) do
            :atomics.put(ref, slot, note(total, way))
            {Queue.push(queue, total + estimate(next, elem(fixed, 4)), next), notes, jumps}
          else
            state
          end
      end
    else
      special(cell, way, next, cost, step, state, fixed)
    end
  end

  defp across(way, here, cost, step, state, fixed) do
    next = here + elem(@deltas, way)

    case :binary.at(elem(fixed, 1), elem(elem(fixed, 0), block(next)) * 1024 + within(next)) do
      0 -> state
      cell -> special(cell, way, next, cost, step, state, fixed)
    end
  end

  defp extra(1), do: 0
  defp extra(2), do: @door
  defp extra(3), do: @avoid

  # A tile that may be taken, or lead somewhere else.
  defp special(cell, way, next, cost, step, state, fixed) do
    cond do
      is_map_key(elem(fixed, 5), next) -> state
      (cell &&& 8) == 0 -> walk(cell, way, next, cost, step, state, fixed)
      true -> through(Map.fetch!(elem(fixed, 3), next), cell, way, next, cost, step, state, fixed)
    end
  end

  defp through(link, cell, way, next, cost, step, state, fixed) do
    {kind, _, to, _, _} = elem(elem(fixed, 2), link)
    allowed = elem(fixed, 7)

    cond do
      (kind == :step or kind == :teleport) and is_map_key(allowed.closed, next) ->
        state

      kind == :step or kind == :teleport ->
        if (cell &&& 3) == 0,
          do: state,
          else: offer(to, cost + step, @by_link, {next - elem(@deltas, way), link}, state, fixed)

      usable?(kind, next, allowed) ->
        state = offer(to, cost + @use, @by_link, {next - elem(@deltas, way), link}, state, fixed)
        walk(cell, way, next, cost, step, state, fixed)

      true ->
        # The tile itself may still be walked over.
        walk(cell, way, next, cost, step, state, fixed)
    end
  end

  defp usable?(_, at, %{closed: closed}) when is_map_key(closed, at), do: false
  defp usable?(:rope, _, allowed), do: allowed.rope
  defp usable?(:shovel, _, allowed), do: allowed.shovel
  defp usable?(_, _, _), do: true

  defp walk(cell, _, _, _, _, state, _) when (cell &&& 3) == 0, do: state

  defp walk(cell, way, next, cost, step, state, fixed),
    do: offer(next, cost + step + extra(cell &&& 3), way, nil, state, fixed)

  # Standing on a ladder works too, and captains hear whoever is near.
  defp standing(own, here, cost, state, fixed) do
    state =
      with true <- (own &&& 8) != 0,
           link = Map.fetch!(elem(fixed, 3), here),
           {kind, _, to, _, _} when kind not in [:step, :teleport] <- elem(elem(fixed, 2), link),
           true <- usable?(kind, here, elem(fixed, 7)) do
        offer(to, cost + @use, @by_link, {here, link}, state, fixed)
      else
        _ -> state
      end

    if (own &&& 16) == 0 do
      state
    else
      for link <- Map.get(elem(fixed, 6), here, []), reduce: state do
        state -> offer(elem(elem(elem(fixed, 2), link), 2), cost + @boat, @by_link, {here, link}, state, fixed)
      end
    end
  end

  defp offer(-1, _, _, _, state, _), do: state

  defp offer(next, total, by, jump, {queue, notes, jumps} = state, fixed) do
    {notes, {ref, _}} = notes(notes, block(next), fixed)
    slot = within(next) + 1
    note = :atomics.get(ref, slot)

    if note == 0 or ((note &&& 1) == 0 and total < note >>> 5) do
      :atomics.put(ref, slot, note(total, by))
      jumps = if jump, do: Map.put(jumps, next, jump), else: jumps
      {Queue.push(queue, total + estimate(next, elem(fixed, 4)), next), notes, jumps}
    else
      # The block may be new even when the offer is not taken.
      if notes == elem(state, 1), do: state, else: {queue, notes, jumps}
    end
  end

  defp notes(notes, block, fixed) do
    case notes do
      %{^block => mine} ->
        {notes, mine}

      _ ->
        mine = {:atomics.new(1024, []), elem(elem(fixed, 0), block) * 1024}
        {Map.put(notes, block, mine), mine}
    end
  end

  # ---- what was found, as something to follow

  defp assemble(atlas, last, notes, jumps) do
    chain = back(last, notes, jumps, [])
    cost = note_of(last, notes) >>> 5
    [{first, _} | rest] = chain
    first = Grid.position(atlas.grid, first)
    leg = %{directions: [], from: first, to: first, link: nil, door: nil}
    {legs, fares, boats} = legs(rest, first, leg, [], 0, [], atlas)

    %__MODULE__{
      legs: legs,
      steps: length(rest),
      cost: cost,
      fares: fares,
      boats: boats,
      path: Enum.map(chain, fn {id, _} -> Grid.position(atlas.grid, id) end)
    }
  end

  defp note_of(id, notes), do: :atomics.get(elem(Map.fetch!(notes, block(id)), 0), within(id) + 1)

  # Each tile of the way with what led to it: a direction or `{:link, number}`.
  defp back(id, notes, jumps, chain) do
    case note_of(id, notes) >>> 1 &&& 15 do
      @start ->
        [{id, nil} | chain]

      @by_link ->
        {from, link} = Map.fetch!(jumps, id)
        back(from, notes, jumps, [{id, {:link, link}} | chain])

      way ->
        back(id - elem(@deltas, way), notes, jumps, [{id, way} | chain])
    end
  end

  defp legs([], _, leg, legs, fares, boats, _) do
    legs = if leg.directions == [], do: legs, else: [turn(leg) | legs]
    {Enum.reverse(legs), fares, Enum.reverse(boats)}
  end

  defp legs([{id, {:link, number}} | rest], before, leg, legs, fares, boats, atlas) do
    link = Link.unpack(elem(atlas.links, number), &Grid.position(atlas.grid, &1))
    here = Grid.position(atlas.grid, id)

    # A link that is stepped on includes the step.
    directions =
      if link.kind in [:step, :teleport], do: [direction(before, link.at) | leg.directions], else: leg.directions

    leg = turn(%{leg | directions: directions, link: link, to: here})
    boats = if link.kind == :npc, do: ["#{link.npc} -> #{link.keyword}" | boats], else: boats
    legs(rest, here, new_leg(here), [leg | legs], fares + link.cost, boats, atlas)
  end

  defp legs([{id, way} | rest], _, leg, legs, fares, boats, atlas) do
    here = Grid.position(atlas.grid, id)

    # A closed door is opened before the step through it.
    {leg, legs} =
      if (Grid.cell(atlas.grid, id) &&& 3) == Grid.door(),
        do: {new_leg(leg.to), [turn(%{leg | door: here}) | legs]},
        else: {leg, legs}

    legs(rest, here, %{leg | directions: [way | leg.directions], to: here}, legs, fares, boats, atlas)
  end

  defp new_leg(from), do: %{directions: [], from: from, to: from, link: nil, door: nil}
  defp turn(leg), do: %{leg | directions: Enum.reverse(leg.directions)}
  defp direction({ax, ay, _}, {bx, by, _}), do: Enum.find_index(@moves, &(&1 == {bx - ax, by - ay}))
end
