defmodule Agents.Hunting.Ground do
  @moduledoc """
  One floor around a hunt, as a rectangle of tiles that are walked on by number. Stairs,
  holes and portals count as walls: nobody changes floor by accident in a fight.

  How far every tile lies from a goal is remembered by the process that asks, since
  hunts repeat their goals; `forget/0` when a ground is left for good.
  """
  import Bitwise
  alias Agents.Hunting.Arsenal

  @far 0xFFFF
  @remembered 400

  defstruct [:x0, :y0, :z, :width, :height, :walkable, :opaque, :exits, :key]

  @doc "Makes a ground from `tile.(x, y)`, which answers `{walkable?, opaque?}`."
  def new(x0, y0, z, width, height, tile) do
    tiles = for y <- 0..(height - 1), x <- 0..(width - 1), do: tile.(x0 + x, y0 + y)
    yes = fn index -> for t <- tiles, into: <<>>, do: if(elem(t, index), do: <<1>>, else: <<0>>) end
    size = %{x0: x0, y0: y0, z: z, width: width, height: height}
    ground = struct!(__MODULE__, Map.merge(size, %{walkable: yes.(0), opaque: yes.(1), key: make_ref()}))
    # Asked for every tile somebody could stand on, many times a second.
    exits = for y <- 0..(height - 1), x <- 0..(width - 1), into: <<>>, do: <<exits(ground, x0 + x, y0 + y)>>
    %{ground | exits: exits}
  end

  defp exits(ground, x, y), do: Enum.count(Arsenal.sides(), fn {dx, dy} -> open?(ground, x + dx, y + dy) end)

  @doc "The floor around a place of the real map."
  def of(atlas, {x, y, z}, radius) do
    size = 2 * radius + 1

    new(x - radius, y - radius, z, size, size, fn x, y ->
      at = {x, y, z}
      cell = Atlas.cell(atlas, at)
      {cell == :walkable and Atlas.link(atlas, at) == nil, Atlas.opaque?(atlas, at)}
    end)
  end

  @doc "The number of a tile, or -1 outside."
  def index(%{x0: x0, y0: y0, width: width, height: height}, x, y) do
    {i, j} = {x - x0, y - y0}
    if i < 0 or j < 0 or i >= width or j >= height, do: -1, else: j * width + i
  end

  def index(ground, {x, y}), do: index(ground, x, y)

  def tile(%{x0: x0, y0: y0, width: width}, index), do: {x0 + rem(index, width), y0 + div(index, width)}

  def open?(ground, x, y) do
    index = index(ground, x, y)
    index >= 0 and :binary.at(ground.walkable, index) == 1
  end

  @doc "Tiles between two of them, whatever stands in the way."
  def gap({ax, ay}, {bx, by}), do: max(abs(ax - bx), abs(ay - by))

  @doc "Which way something lies: -1, 0 or 1."
  def sign(0), do: 0
  def sign(number) when number > 0, do: 1
  def sign(_), do: -1

  @doc "Whether something thrown from one tile reaches the other."
  def clear?(ground, {ax, ay}, {bx, by}) do
    steps = max(abs(bx - ax), abs(by - ay))

    steps < 2 or
      Enum.all?(1..(steps - 1), fn step ->
        index = index(ground, near(ax + (bx - ax) * step / steps), near(ay + (by - ay) * step / steps))
        index >= 0 and :binary.at(ground.opaque, index) == 0
      end)
  end

  # Halves go up, as for the client and the gateway.
  defp near(number), do: floor(number + 0.5)

  # ---- how far things are

  @doc "Steps from every tile to the goal, for `at/2`."
  def field(ground, {x, y}) do
    start = index(ground, x, y)
    known = Process.get(__MODULE__, %{})
    name = {ground.key, start}

    case known do
      %{^name => field} ->
        field

      _ ->
        field = flood(ground, start)
        known = if map_size(known) >= @remembered, do: %{}, else: known
        Process.put(__MODULE__, Map.put(known, name, field))
        field
    end
  end

  def forget, do: Process.delete(__MODULE__)

  @doc "Steps in a field, or `far/0` where nobody gets."
  def at(_, -1), do: @far
  def at(field, index), do: :binary.at(field, 2 * index) <<< 8 ||| :binary.at(field, 2 * index + 1)
  def far, do: @far

  @doc "Steps between two tiles, or `:infinity`."
  def steps(ground, {x, y}, goal) do
    index = index(ground, x, y)
    far = if index < 0, do: @far, else: at(field(ground, goal), index)
    if far == @far, do: :infinity, else: far
  end

  defp flood(%{width: width, height: height}, -1), do: :binary.copy(<<@far::16>>, width * height)

  defp flood(%{width: width, height: height, walkable: walkable}, start) do
    size = width * height
    seen = :atomics.new(size, signed: false)
    :atomics.put(seen, start + 1, 1)
    spread([start], 1, {width, size, walkable, seen})

    for index <- 1..size, into: <<>> do
      # Kept one higher than it is, for 0 to mean unseen.
      case :atomics.get(seen, index) do
        0 -> <<@far::16>>
        steps -> <<steps - 1::16>>
      end
    end
  end

  defp spread([], _, _), do: :ok

  defp spread(ring, steps, {width, size, _, _} = map) do
    ring
    |> Enum.reduce([], fn here, next ->
      column = rem(here, width)
      next = if here >= width, do: reach(here - width, steps, map, next), else: next
      next = if column < width - 1, do: reach(here + 1, steps, map, next), else: next
      next = if here + width < size, do: reach(here + width, steps, map, next), else: next
      if column > 0, do: reach(here - 1, steps, map, next), else: next
    end)
    |> spread(steps + 1, map)
  end

  defp reach(tile, steps, {_, _, walkable, seen}, next) do
    if :binary.at(walkable, tile) == 1 and :atomics.get(seen, tile + 1) == 0 do
      :atomics.put(seen, tile + 1, steps + 1)
      [tile | next]
    else
      next
    end
  end

  @doc "How many of the four sides of a tile are open."
  def ways(ground, x, y) do
    case index(ground, x, y) do
      -1 -> exits(ground, x, y)
      index -> :binary.at(ground.exits, index)
    end
  end

  @doc """
  Cheapest way out of trouble: every tile costs one step plus its danger, and the end is
  wherever the whole trip and the stay there cost least. Running away from one monster is
  not an excuse to run into five others. `danger` maps tiles to numbers, 0 when missing.
  """
  def escape(ground, {x, y}, danger, taken, far \\ 45) do
    case index(ground, x, y) do
      -1 ->
        []

      start ->
        state = %{
          cost: %{start => 0},
          parent: %{},
          done: MapSet.new(),
          best: start,
          price: harm(danger, start) * 12,
          buckets: %{0 => [start]}
        }

        state = empty_buckets(state, 0, {ground, start, danger, taken, far * 4})
        way(ground, state.parent, state.best, start, [])
    end
  end

  defp harm(danger, tile), do: Map.get(danger, tile, 0)

  defp way(_, _, start, start, path), do: path

  defp way(ground, parent, here, start, path),
    do: way(ground, parent, Map.fetch!(parent, here), start, [tile(ground, here) | path])

  # Costs are small: buckets of a quarter step replace a heap. What lands in the bucket
  # being emptied waits its turn in it.
  defp empty_buckets(state, bucket, {_, _, _, _, limit}) when bucket >= limit, do: state

  defp empty_buckets(state, bucket, context) do
    case Map.pop(state.buckets, bucket) do
      {nil, buckets} when map_size(buckets) == 0 ->
        state

      {nil, _} ->
        empty_buckets(state, bucket + 1, context)

      {tiles, buckets} ->
        tiles
        |> Enum.reverse()
        |> Enum.reduce(%{state | buckets: buckets}, &settle(&1, &2, bucket, context))
        |> empty_buckets(bucket, context)
    end
  end

  defp settle(here, state, bucket, {ground, start, danger, taken, _}) do
    if MapSet.member?(state.done, here) do
      state
    else
      paid = Map.fetch!(state.cost, here)
      price = paid * 0.35 + harm(danger, here) * 12
      state = %{state | done: MapSet.put(state.done, here)}
      state = if price < state.price, do: %{state | best: here, price: price}, else: state
      {x, y} = tile(ground, here)

      Enum.reduce(Arsenal.sides(), state, fn {dx, dy}, state ->
        next = index(ground, x + dx, y + dy)

        if next < 0 or :binary.at(ground.walkable, next) == 0 or MapSet.member?(state.done, next) or
             (here == start and MapSet.member?(taken, next)) do
          state
        else
          total = paid + 1 + harm(danger, next)

          # Numbers come before atoms: nothing paid yet is more than any price.
          if total >= Map.get(state.cost, next, :unpaid) do
            state
          else
            slot = max(bucket, floor(total * 4))

            %{
              state
              | cost: Map.put(state.cost, next, total),
                parent: Map.put(state.parent, next, here),
                buckets: Map.update(state.buckets, slot, [next], &[next | &1])
            }
          end
        end
      end)
    end
  end
end
