defmodule Atlas.Grid do
  @moduledoc """
  Every tile of the map, in blocks of 32 by 32, of which only the ones with something
  in them are kept. A tile is one integer, its id: floor, row and column in 4, 12 and
  12 bits, so a neighbour is an addition away. An empty border surrounds the map, so
  nobody walking on it has to ask where it ends.

  The byte of a tile says how it can be walked (`blocked/0` and the others), and has a
  bit for protection zones, one for tiles with a link, one for tiles from which a
  captain hears you, and one for what blocks the way but not the view.
  """
  import Bitwise

  @border 32
  @block 1024

  defstruct [:x0, :y0, :width, :height, :floors, :blocks, :cells, :color_blocks, :colors, :region_blocks, :regions]

  def blocked, do: 0
  def walkable, do: 1
  @doc "A closed door that anybody can open."
  def door, do: 2
  @doc "Walkable, but it hurts or belongs to a house."
  def avoid, do: 3

  def protection, do: 4
  def linked, do: 8
  def harbour, do: 16
  def clear, do: 32

  # Water and lava, by their colours on the minimap.
  @clear [51, 192]

  @doc "The id of a position, or -1 outside the map."
  def id(%{x0: x0, y0: y0, width: width, height: height, floors: floors}, {x, y, z})
      when x >= x0 and y >= y0 and x < x0 + width and y < y0 + height and z >= 0 and z < floors do
    z <<< 24 ||| (y - y0 + @border) <<< 12 ||| x - x0 + @border
  end

  def id(_, _), do: -1

  def position(grid, id) do
    {(id &&& 0xFFF) - @border + grid.x0, (id >>> 12 &&& 0xFFF) - @border + grid.y0, id >>> 24}
  end

  @doc "Which block a tile is in, out of 2^18."
  defmacro block(id), do: quote(do: (unquote(id) >>> 10 &&& 0x3FF80) ||| (unquote(id) >>> 5 &&& 0x7F))
  @doc "Where in its block a tile is."
  defmacro within(id), do: quote(do: (unquote(id) >>> 7 &&& 0x3E0) ||| (unquote(id) &&& 31))

  @doc "The whole byte of a tile."
  def cell(_, -1), do: 0
  def cell(grid, id), do: :binary.at(grid.cells, elem(grid.blocks, block(id)) * @block + within(id))

  @doc "The colour of a tile on the minimap."
  def color(_, -1), do: 0
  def color(grid, id), do: :binary.at(grid.colors, elem(grid.color_blocks, block(id)) * @block + within(id))

  @doc """
  The number of the area a tile belongs to: everything that can be walked to from it
  without stairs, holes or boats. 0 for a tile nobody can stand on.
  """
  def region(_, -1), do: 0

  def region(grid, id) do
    slot = elem(grid.blocks, block(id))

    case elem(grid.region_blocks, slot) do
      # Most blocks touch a single area, and then its number is enough.
      only when only >= 0 -> if((cell(grid, id) &&& 3) == 0, do: 0, else: only)
      many -> :binary.decode_unsigned(binary_part(grid.regions, (-many - 1) * @block * 2 + within(id) * 2, 2))
    end
  end

  @doc "The colours of one floor, row by row, for drawing a map."
  def floor(grid, z) do
    for y <- 0..(grid.height - 1), into: <<>> do
      row = z <<< 24 ||| (y + @border) <<< 12

      for(x <- 0..div(grid.width - 1, 32), into: <<>>, do: colors_of_row(grid, row ||| x * 32 + @border))
      |> binary_part(0, grid.width)
    end
  end

  defp colors_of_row(grid, id),
    do: binary_part(grid.colors, elem(grid.color_blocks, block(id)) * @block + within(id), 32)

  @doc """
  Cuts a plain grid, one byte a tile, floor after floor and row after row, into blocks.
  Answers where each block went and the blocks themselves, the first of them empty.
  `marks` are bits to add, by id, and `keep` are ids whose blocks are wanted even empty.
  With `colors`, a plain grid too, what can be seen over is marked `clear/0`; blocks with
  nothing but that, which is most of the sea, share a place when they are the same.
  """
  def cut(plain, %{width: width, height: height, floors: floors}, marks \\ %{}, keep \\ [], colors \\ nil) do
    marked = Enum.group_by(marks, fn {id, _} -> block(id) end, fn {id, bits} -> {within(id), bits} end)
    kept = MapSet.new(keep, &block/1)
    empty = :binary.copy(<<0>>, @block)
    plane = width * height

    {blocks, pieces, _, _} =
      for z <- 0..(floors - 1),
          by <- 0..div(height - 1, 32),
          bx <- 0..div(width - 1, 32),
          reduce: {%{}, [empty], 1, %{}} do
        {blocks, pieces, next, shared} ->
          across = min(32, width - bx * 32)
          pad = :binary.copy(<<0>>, 32 - across)
          rows = min(32, height - by * 32)
          at = z * plane + by * 32 * width + bx * 32

          piece = fn plain ->
            lines = for row <- 0..(rows - 1), do: [binary_part(plain, at + row * width, across), pad]
            IO.iodata_to_binary([lines, :binary.copy(<<0>>, (32 - rows) * 32)])
          end

          tiles = piece.(plain)
          piece = if colors, do: clear(tiles, piece.(colors)), else: tiles
          number = z <<< 14 ||| (by + 1) <<< 7 ||| bx + 1

          cond do
            tiles != empty or is_map_key(marked, number) or number in kept ->
              piece = mark(piece, Map.get(marked, number, []))
              {Map.put(blocks, number, next), [piece | pieces], next + 1, shared}

            piece == empty ->
              {blocks, pieces, next, shared}

            place = shared[piece] ->
              {Map.put(blocks, number, place), pieces, next, shared}

            true ->
              {Map.put(blocks, number, next), [piece | pieces], next + 1, Map.put(shared, piece, next)}
          end
      end

    where = List.to_tuple(for number <- 0..((1 <<< 18) - 1), do: Map.get(blocks, number, 0))
    {where, pieces |> Enum.reverse() |> IO.iodata_to_binary()}
  end

  defp clear(tiles, colors) do
    if :binary.match(colors, for(color <- @clear, do: <<color>>)) == :nomatch do
      tiles
    else
      for {tile, color} <- Enum.zip(:binary.bin_to_list(tiles), :binary.bin_to_list(colors)), into: <<>> do
        if (tile &&& 3) == 0 and color in @clear, do: <<tile ||| clear()>>, else: <<tile>>
      end
    end
  end

  defp mark(piece, []), do: piece

  defp mark(piece, marks) do
    marks
    |> Enum.sort()
    |> Enum.reduce({piece, 0, []}, fn {at, bits}, {piece, from, out} ->
      {piece, at + 1, [out, binary_part(piece, from, at - from), :binary.at(piece, at) ||| bits]}
    end)
    |> then(fn {piece, from, out} -> IO.iodata_to_binary([out, binary_part(piece, from, @block - from)]) end)
  end
end
