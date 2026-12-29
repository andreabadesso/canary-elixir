defmodule Agents.Aside do
  @moduledoc """
  Where to step back to when two meet in a passage one tile wide.

  Not in `Atlas`: the map is baked with the code there, so a change of it gives the map a
  new place on disk, and the service would have to start again for the same map.
  """
  import Bitwise
  alias Atlas.Grid

  @doc """
  The steps from here to the nearest tile where somebody else can get past, none when this
  is one, or nil without any in `limit` steps. Nobody walks through the `occupied` ones.
  """
  def steps(%Atlas{grid: grid}, from, occupied, limit) do
    free? = &((Grid.cell(grid, Grid.id(grid, &1)) &&& 3 + Grid.linked()) == Grid.walkable())
    retreat([{from, []}], MapSet.new(occupied) |> MapSet.put(from), free?, limit)
  end

  defp retreat([], _, _, _), do: nil

  # All tiles as many steps away at once.
  defp retreat(edge, seen, free?, left) do
    case Enum.find(edge, fn {at, _} -> passable?(at, free?) end) do
      {_, steps} ->
        Enum.reverse(steps)

      nil when left == 0 ->
        nil

      nil ->
        {next, seen} =
          for {at, steps} <- edge, direction <- 0..7, to = beside(at, direction), free?.(to), reduce: {[], seen} do
            {next, seen} ->
              if to in seen, do: {next, seen}, else: {[{to, [direction | steps]} | next], MapSet.put(seen, to)}
          end

        retreat(Enum.reverse(next), seen, free?, left - 1)
    end
  end

  # Whoever stands here cuts nobody off: from each tile around one gets to all the others.
  defp passable?(at, free?) do
    case for(direction <- 0..7, to = beside(at, direction), free?.(to), do: to) do
      [] -> false
      [first | others] -> joined([first], others) == []
    end
  end

  defp joined([], others), do: others

  defp joined([{x, y, _} | rest], others) do
    {near, far} = Enum.split_with(others, fn {to_x, to_y, _} -> max(abs(to_x - x), abs(to_y - y)) <= 1 end)
    joined(near ++ rest, far)
  end

  defp beside({x, y, z}, direction) do
    {dx, dy} = Atlas.Route.move(direction)
    {x + dx, y + dy, z}
  end
end
