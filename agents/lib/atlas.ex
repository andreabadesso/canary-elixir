defmodule Atlas do
  @moduledoc """
  What there is to know about a world that does not change while it runs: the map and
  the ways across it, towns, people, monsters and where they live, and in `Atlas.Lore`
  the facts about items, shops and spells.

  `Atlas.Baker` makes it once from the gateway's data. A node keeps a single copy:
  `share/1` at the start, `shared/0` wherever it is needed, at no cost for the process
  that asks. Positions are `{x, y, z}`.
  """
  alias Atlas.{Grid, Link, Lore}

  defstruct [
    :grid,
    :lore,
    :links,
    :link_at,
    :boats,
    :exits,
    :doors,
    :towns,
    :npcs,
    :names,
    :spawns,
    :spawns_of,
    :spawns_in
  ]

  @facts "atlas.etf"
  @grids ~w(cells colors regions)a

  # ---- one copy for everybody

  def share(%__MODULE__{} = atlas), do: :persistent_term.put(__MODULE__, atlas)
  def shared, do: :persistent_term.get(__MODULE__)

  @doc "Writes a baked atlas to a directory."
  def save(%__MODULE__{} = atlas, directory) do
    File.mkdir_p!(directory)
    for grid <- @grids, do: File.write!(Path.join(directory, "#{grid}.bin"), Map.fetch!(atlas.grid, grid))
    small = %{atlas | grid: Map.merge(atlas.grid, Map.new(@grids, &{&1, nil}))}
    File.write!(Path.join(directory, @facts), :erlang.term_to_binary(small, [:deterministic, compressed: 6]))
  end

  @doc """
  Reads what `save/2` wrote. With `colors: false` it leaves out what only a drawing of
  the map needs, a third of its memory; then `color/2` does not work.
  """
  def load(directory, options \\ []) do
    # The atoms and structs of the file are those of this library.
    Code.ensure_all_loaded!([Grid, Link, Lore])
    atlas = directory |> Path.join(@facts) |> File.read!() |> :erlang.binary_to_term()
    wanted = if Keyword.get(options, :colors, true), do: @grids, else: @grids -- [:colors]
    grids = Map.new(wanted, &{&1, File.read!(Path.join(directory, "#{&1}.bin"))})
    %{atlas | grid: Map.merge(atlas.grid, grids)}
  end

  # ---- tiles

  @doc "How a tile can be walked: `:blocked`, `:walkable`, `:door` or `:avoid`."
  def cell(atlas, position), do: elem({:blocked, :walkable, :door, :avoid}, rem(byte(atlas, position), 4))
  def protected?(atlas, position), do: Bitwise.band(byte(atlas, position), Grid.protection()) != 0
  def color(atlas, position), do: Grid.color(atlas.grid, Grid.id(atlas.grid, position))

  @doc "Whether nobody can see over a tile: a wall, but not water or lava."
  def opaque?(atlas, position), do: Bitwise.band(byte(atlas, position), 3 + Grid.clear()) == 0
  def door_item(atlas, position), do: atlas.doors[Grid.id(atlas.grid, position)]

  @doc "The way that starts on a tile, or nil."
  def link(atlas, position) do
    with number when number != nil <- atlas.link_at[Grid.id(atlas.grid, position)], do: link_number(atlas, number)
  end

  defp link_number(atlas, number), do: Link.unpack(elem(atlas.links, number), &Grid.position(atlas.grid, &1))
  defp byte(atlas, position), do: Grid.cell(atlas.grid, Grid.id(atlas.grid, position))

  @doc "The way from one place to another; see `Atlas.Route.find/4`."
  defdelegate route(atlas, from, goal, options \\ []), to: Atlas.Route, as: :find

  # ---- places

  @doc "Tiles between two places on one floor, or nil."
  def distance({ax, ay, z}, {bx, by, z}), do: max(abs(ax - bx), abs(ay - by))
  def distance(_, _), do: nil

  @doc "Rough separation that also counts floors."
  def apart({ax, ay, az}, {bx, by, bz}), do: max(abs(ax - bx), abs(ay - by)) + abs(az - bz) * 15

  @doc "A town by its name, however it is written: `%{id: _, name: _, temple: _}` or nil."
  def town(atlas, name) do
    wanted = letters(name)
    Enum.find(atlas.towns, &(letters(&1.name) == wanted))
  end

  defp letters(name), do: name |> String.downcase() |> String.replace(~r/[^a-z]/, "")

  @doc "The links of captains and their like that end in a town."
  def landings(atlas, town) do
    keyword = String.downcase(town)

    for {:npc, _, _, _, {_, ^keyword, _, _}} = link <- Tuple.to_list(atlas.links),
        do: Link.unpack(link, &Grid.position(atlas.grid, &1))
  end

  @doc "The town whose temple is closest, for describing places, and how far it is."
  def nearest_town(atlas, {x, y, _}) do
    far = fn %{temple: {tx, ty, _}} -> (tx - x) * (tx - x) + (ty - y) * (ty - y) end
    town = Enum.min_by(atlas.towns, far)
    {town, round(:math.sqrt(far.(town)))}
  end

  @doc "Where a place is, in words: `120 tiles northeast of Thais, 2 floors underground`."
  def describe(atlas, {x, y, z} = position) do
    {%{name: name, temple: {tx, ty, _}}, far} = nearest_town(atlas, position)
    {dx, dy} = {x - tx, y - ty}
    south = if abs(dy) > abs(dx) / 2, do: if(dy < 0, do: "north", else: "south"), else: ""
    east = if abs(dx) > abs(dy) / 2, do: if(dx < 0, do: "west", else: "east"), else: ""

    depth =
      cond do
        z > 7 -> ", #{floors(z - 7)} underground"
        z < 7 -> ", #{floors(7 - z)} up"
        true -> ""
      end

    if(far < 15, do: "central #{name}", else: "#{far} tiles #{south}#{east} of #{name}") <> depth
  end

  defp floors(1), do: "1 floor"
  defp floors(count), do: "#{count} floors"

  # Rashid changes city every day; the same table as the world's own script, from Sunday on.
  @rashid {{32328, 31782, 6}, {32207, 31155, 7}, {32300, 32837, 7}, {32577, 32753, 7}, {33066, 32879, 6},
           {33235, 32483, 7}, {33166, 31810, 6}}
  def rashid_on(date), do: elem(@rashid, Date.day_of_week(date, :sunday) - 1)

  @doc """
  The people whose name contains `query`, closest to `near` first when it is given:
  `%{name: _, at: _, distance: _}`. `today` is the date where the world runs.
  """
  def find_npcs(atlas, query, near \\ nil, today \\ today()) do
    wanted = String.downcase(query)

    (atlas.npcs ++ [{"Rashid", rashid_on(today)}])
    |> Enum.filter(fn {name, _} -> String.contains?(String.downcase(name), wanted) end)
    |> Enum.map(fn {name, at} -> %{name: name, at: at, distance: if(near, do: apart(near, at), else: 0)} end)
    |> Enum.sort_by(& &1.distance)
  end

  defp today, do: :calendar.local_time() |> elem(0) |> Date.from_erl!()

  # ---- monsters and where they live

  @doc "The monsters that appear within `radius` tiles of a place, as `{name, position}`."
  def spawns_near(atlas, {x, y, z} = position, radius) do
    import Bitwise

    for gx <- ((x - radius) >>> 4)..((x + radius) >>> 4)//1,
        gy <- ((y - radius) >>> 4)..((y + radius) >>> 4)//1,
        number <- Map.get(atlas.spawns_in, {gx, gy, z}, []),
        {_, at} = spawn = spawn_number(atlas, number),
        distance(position, at) <= radius,
        do: spawn
  end

  defp spawn_number(atlas, number) do
    {name, id} = elem(atlas.spawns, number)
    {elem(atlas.names, name), Grid.position(atlas.grid, id)}
  end

  @chunk 24
  @doc """
  Places where a monster lives in numbers, best first: `%{at: _, count: _, others: _,
  distance: _}`, where `others` counts the monsters that live around there with it.
  """
  def hunting_grounds(atlas, name, near \\ nil) do
    wanted = String.downcase(name)
    places = for number <- Map.get(atlas.spawns_of, wanted, []), do: atlas |> spawn_number(number) |> elem(1)

    places
    |> Enum.with_index()
    |> Enum.group_by(fn {{x, y, z}, _} -> {div(x, @chunk), div(y, @chunk), z} end)
    |> Map.values()
    |> Enum.sort_by(fn [{_, first} | _] -> first end)
    |> Enum.map(fn members ->
      at = middle(for {place, _} <- members, do: place)

      others =
        for({other, _} <- spawns_near(atlas, at, 15), String.downcase(other) != wanted, do: other)
        |> Enum.frequencies()

      %{at: at, count: length(members), others: others, distance: if(near, do: apart(near, at), else: 0)}
    end)
    |> Enum.sort_by(&(&1.distance - min(&1.count, 12) * 12))
  end

  # The one closest to the middle of them all.
  defp middle(places) do
    count = length(places)
    cx = Enum.sum_by(places, &elem(&1, 0))
    cy = Enum.sum_by(places, &elem(&1, 1))
    Enum.min_by(places, fn {x, y, _} -> (x * count - cx) ** 2 + (y * count - cy) ** 2 end)
  end
end
