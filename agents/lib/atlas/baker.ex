defmodule Atlas.Baker do
  @moduledoc """
  Makes an atlas from the files the gateway's own scripts bake out of the map and the
  world's scripts: `world.json`, `cells.bin.gz`, `colors.bin.gz`, `items.json`,
  `knowledge.json`, `attacks.json` and, once the world has told it, `bestiary.json`.

      MIX_ENV=test mix run --no-start -e 'Atlas.Baker.run("../gateway/data", "atlas")'

  (In the test environment because the others want to be told about a login service.)

  What comes out holds the map of a game that belongs to somebody: do not publish it.
  """
  import Bitwise
  import Atlas.Grid, only: [block: 1, within: 1]
  alias Atlas.{Grid, Link, Lore}

  def run(from, to) do
    json = fn name -> from |> Path.join(name) |> File.read!() |> decode() end
    plain = fn name -> from |> Path.join(name) |> File.read!() |> :zlib.gunzip() end
    # Without them everybody would hunt as if no monster ever hit back, and nothing would say so.
    bestiary = if File.exists?(Path.join(from, "bestiary.json")), do: json.("bestiary.json"), else: []
    attacks = if bestiary == [], do: {[]}, else: json.("attacks.json")

    bake(json.("world.json"), plain.("cells.bin.gz"), plain.("colors.bin.gz"), %{
      items: json.("items.json"),
      knowledge: json.("knowledge.json"),
      bestiary: bestiary,
      attacks: attacks
    })
    |> Atlas.save(to)
  end

  @doc "The same from what the files hold, objects being lists of pairs in the order they were written."
  def bake(world, cells, colors, facts) do
    size = %{
      x0: get(world, "x0"),
      y0: get(world, "y0"),
      width: get(world, "width"),
      height: get(world, "height"),
      floors: get(world, "floors")
    }

    id = &Grid.id(size, &1)
    links = for link <- get(world, "links"), do: Link.pack(link(link), id)
    numbered = Enum.with_index(links)
    link_at = link_at(numbered)
    boats = boats(numbered)
    landings = for {_, _, to, _, _} <- links, to >= 0, uniq: true, do: to

    marks =
      for {at, _} <- boats, dy <- -2..2, dx <- -2..2, into: Map.new(link_at, fn {at, _} -> {at, Grid.linked()} end) do
        {at + dy * 4096 + dx, Grid.harbour()}
      end

    both = for {at, _} <- boats, dy <- -2..2, dx <- -2..2, at = at + dy * 4096 + dx, is_map_key(link_at, at), do: at
    marks = Map.merge(marks, Map.new(both, &{&1, Grid.linked() ||| Grid.harbour()}))

    {blocks, cells} = Grid.cut(cells, size, marks, landings, colors)
    {color_blocks, colors} = Grid.cut(colors, size)

    grid =
      struct!(Grid, Map.merge(size, %{blocks: blocks, cells: cells, color_blocks: color_blocks, colors: colors}))
      |> regions(landings)

    spawns = for spawn <- get(world, "spawns"), do: {get(spawn, "name"), position(get(spawn, "at"))}
    names = spawns |> Enum.map(&elem(&1, 0)) |> Enum.uniq()
    numbers = names |> Enum.with_index() |> Map.new()

    %Atlas{
      grid: grid,
      lore: lore(facts),
      links: List.to_tuple(links),
      link_at: link_at,
      boats: boats,
      exits: exits(grid, links),
      doors: Map.new(pairs(get(world, "doors")), fn {at, item} -> {id.(written(at)), item} end),
      towns:
        for(t <- get(world, "towns"), do: %{id: get(t, "id"), name: get(t, "name"), temple: position(get(t, "temple"))}),
      npcs: for(npc <- get(world, "npcs"), do: {get(npc, "name"), position(get(npc, "at"))}),
      names: List.to_tuple(names),
      spawns: List.to_tuple(for {name, at} <- spawns, do: {numbers[name], id.(at)}),
      spawns_of: grouped(spawns, fn {name, _} -> String.downcase(name) end),
      spawns_in: grouped(spawns, fn {_, {x, y, z}} -> {x >>> 4, y >>> 4, z} end)
    }
  end

  defp grouped(list, key) do
    list |> Enum.with_index() |> Enum.group_by(fn {entry, _} -> key.(entry) end, &elem(&1, 1))
  end

  defp link(link) do
    %Link{
      kind: Link.kind(get(link, "kind")),
      at: position(get(link, "at")),
      to: position(get(link, "to")),
      item: get(link, "itemId"),
      npc: get(link, "npc"),
      keyword: get(link, "keyword"),
      cost: get(link, "cost") || 0,
      quest: get(link, "quest")
    }
  end

  # Stairs win over anything else on the same tile, the last of them; of the rest, the first.
  defp link_at(numbered) do
    for {{kind, at, _, _, _}, number} <- numbered, kind != :npc, at >= 0, reduce: %{} do
      found -> if kind == :step, do: Map.put(found, at, number), else: Map.put_new(found, at, number)
    end
  end

  # Captains in the order of the file, each with everywhere they sail to.
  defp boats(numbered) do
    sailing = for {{:npc, at, _, _, {npc, _, _, _}}, number} <- numbered, at >= 0, do: {{npc, at}, number}
    links = Enum.group_by(sailing, &elem(&1, 0), &elem(&1, 1))
    for {{_, at} = captain, _} <- Enum.uniq_by(sailing, &elem(&1, 0)), do: {at, links[captain]}
  end

  # ---- areas

  # Numbers every area that can be walked without stairs, holes or boats. Whoever lands
  # on a blocked tile can still walk off it.
  defp regions(grid, landings) do
    # Blocks that share a slot have nothing in them that can be walked.
    slots = grid |> blocks_used() |> Enum.sort() |> Enum.uniq_by(&elem(&1, 0))
    found = :atomics.new((length(slots) + 1) * 1024, [])
    for id <- landings, do: put(found, grid, id, -1)

    open =
      for {slot, block} <- slots,
          {byte, within} <- grid.cells |> binary_part(slot * 1024, 1024) |> :binary.bin_to_list() |> Enum.with_index(),
          (byte &&& 3) != 0,
          do: from_block(block, within)

    count =
      for id <- Enum.sort(open), reduce: 0 do
        count ->
          if at(found, grid, id) > 0 do
            count
          else
            put(found, grid, id, count + 1)
            flood([id], count + 1, found, grid)
            count + 1
          end
      end

    count =
      for id <- landings, at(found, grid, id) == -1, reduce: count do
        count -> put(found, grid, id, count + 1) && count + 1
      end

    if count > 0xFFFF, do: raise("the map has #{count} areas; widen the numbers in Atlas.Grid.region/2")

    {where, pieces, _} =
      for {slot, _} <- slots, reduce: {[0], [], 0} do
        {where, pieces, many} ->
          numbers = for within <- 1..1024, do: max(:atomics.get(found, slot * 1024 + within), 0)
          bytes = grid.cells |> binary_part(slot * 1024, 1024) |> :binary.bin_to_list()

          case numbers |> Enum.reject(&(&1 == 0)) |> Enum.uniq() do
            [] ->
              {[0 | where], pieces, many}

            [only] ->
              if(plain?(numbers, bytes), do: {[only | where], pieces, many}, else: whole(numbers, where, pieces, many))

            _ ->
              whole(numbers, where, pieces, many)
          end
      end

    %{
      grid
      | region_blocks: where |> Enum.reverse() |> List.to_tuple(),
        regions: pieces |> Enum.reverse() |> IO.iodata_to_binary()
    }
  end

  defp whole(numbers, where, pieces, many) do
    {[-many - 1 | where], [for(number <- numbers, into: <<>>, do: <<number::16>>) | pieces], many + 1}
  end

  # No landing on a blocked tile, which the byte of the tile would not tell.
  defp plain?(numbers, bytes),
    do: Enum.zip(numbers, bytes) |> Enum.all?(fn {number, byte} -> number == 0 or (byte &&& 3) != 0 end)

  defp blocks_used(grid) do
    for {slot, block} <- grid.blocks |> Tuple.to_list() |> Enum.with_index(), slot > 0, do: {slot, block}
  end

  defp from_block(block, within) do
    (block >>> 14) <<< 24 ||| (block >>> 7 &&& 0x7F) <<< 17 ||| (within >>> 5) <<< 12 ||| (block &&& 0x7F) <<< 5 |||
      (within &&& 31)
  end

  defp at(found, grid, id), do: :atomics.get(found, elem(grid.blocks, block(id)) * 1024 + within(id) + 1)

  defp put(found, grid, id, number),
    do: :atomics.put(found, elem(grid.blocks, block(id)) * 1024 + within(id) + 1, number)

  @around for dy <- -1..1, dx <- -1..1, {dx, dy} != {0, 0}, do: dy * 4096 + dx
  defp flood([], _, _, _), do: :ok

  defp flood([here | rest], number, found, grid) do
    @around
    |> Enum.reduce(rest, fn step, rest ->
      next = here + step
      known = at(found, grid, next)

      if known == -1 or (known == 0 and (Grid.cell(grid, next) &&& 3) != 0) do
        put(found, grid, next, number)
        [next | rest]
      else
        rest
      end
    end)
    |> flood(number, found, grid)
  end

  # The ways out of each area, without saying the same twice.
  defp exits(grid, links) do
    for {kind, at, to, _, fare} <- links, at >= 0, to >= 0, reduce: %{} do
      exits ->
        there = Grid.region(grid, to)
        {_, _, cost, quest} = fare || {nil, nil, 0, nil}
        kind = if kind in [:npc, :rope, :shovel], do: kind, else: :open

        for from <- Atlas.Route.regions_around(grid, Grid.position(grid, at), if(kind == :npc, do: 2, else: 1)),
            from != there,
            reduce: exits do
          exits ->
            Map.update(
              exits,
              from,
              MapSet.new([{there, kind, cost, quest != nil}]),
              &MapSet.put(&1, {there, kind, cost, quest != nil})
            )
        end
    end
    |> Map.new(fn {from, ways} -> {from, MapSet.to_list(ways)} end)
  end

  # ---- facts

  defp lore(%{items: items, knowledge: knowledge, bestiary: bestiary} = facts) do
    attacks = Map.new(pairs(facts[:attacks]))
    items = for({id, name} <- pairs(items), do: {String.to_integer(id), name}) |> Enum.sort()
    named = in_order(for {id, name} <- items, do: {String.downcase(name), id})
    npcs = for {name, npc} <- pairs(get(knowledge, "npcs")), do: {name, npc(npc)}

    monsters =
      for monster <- bestiary, monster = monster(monster, attacks), do: {String.downcase(monster.name), monster}

    %Lore{
      items: Map.new(items),
      named: List.to_tuple(named),
      numbers: named |> Enum.with_index() |> Map.new(fn {{name, _}, number} -> {name, number} end),
      npcs: Map.new(npcs),
      shops: Map.new(in_order(for {name, npc} <- npcs, row <- npc.shop, do: {row.id, {name, row}})),
      foods: MapSet.new(get(knowledge, "foods")),
      spells: for(spell <- get(knowledge, "spells"), do: spell(spell)),
      monsters: Map.new(monsters),
      order: monsters |> Enum.map(&elem(&1, 0)) |> Enum.uniq()
    }
  end

  # The values of each key together, keys by their first appearance.
  defp in_order(pairs) do
    values = Enum.group_by(pairs, &elem(&1, 0), &elem(&1, 1))
    for {key, _} <- Enum.uniq_by(pairs, &elem(&1, 0)), do: {key, values[key]}
  end

  defp npc(npc) do
    shop =
      for row <- get(npc, "shop") do
        %{
          id: get(row, "id"),
          name: get(row, "name"),
          buy: get(row, "buy"),
          sell: get(row, "sell"),
          sub_type: get(row, "subType")
        }
      end

    %{role: get(npc, "role"), keywords: get(npc, "keywords"), shop: shop}
  end

  defp spell(spell) do
    %{
      name: get(spell, "name"),
      words: get(spell, "words"),
      group: get(spell, "group"),
      level: get(spell, "level"),
      mana: get(spell, "mana"),
      vocations: get(spell, "vocations"),
      range: get(spell, "range"),
      aggressive: get(spell, "aggressive"),
      need_target: get(spell, "needTarget")
    }
  end

  defp monster(monster, attacks) do
    name = get(monster, "name")

    %{
      name: name,
      hp: get(monster, "hp"),
      exp: get(monster, "exp"),
      speed: get(monster, "speed"),
      armor: get(monster, "armor"),
      defense: get(monster, "defense"),
      hostile: get(monster, "hostile"),
      boss: get(monster, "boss"),
      max_hit: get(monster, "maxHit"),
      class: get(monster, "class"),
      elements: Map.new(pairs(get(monster, "elements"))),
      # As they were written: of two that are as strong the first is told first.
      element_order: for({element, _} <- pairs(get(monster, "elements")), do: element),
      attacks:
        for attack <- list(attacks[String.downcase(name)]) do
          Map.new([:every, :chance, :low, :high, :reach], &{&1, get(attack, Atom.to_string(&1))})
        end,
      loot:
        for loot <- list(get(monster, "loot")) do
          %{id: get(loot, "id"), name: get(loot, "name"), chance: get(loot, "chance"), max: get(loot, "max")}
        end
    }
  end

  # Lua writes an empty table as a list or as an object, as it pleases.
  defp pairs({pairs}), do: pairs
  defp pairs(_), do: []
  defp list(list) when is_list(list), do: list
  defp list(_), do: []

  # ---- the files

  defp get({pairs}, key) do
    case List.keyfind(pairs, key, 0) do
      {_, value} -> value
      nil -> nil
    end
  end

  defp position(at), do: {get(at, "x"), get(at, "y"), get(at, "z")}
  defp written(at), do: at |> String.split(",") |> Enum.map(&String.to_integer/1) |> List.to_tuple()

  # Objects as `{pairs}`: their order decides between equals, as it does in the gateway.
  defp decode(text) do
    {value, _, _} =
      JSON.decode(text, nil,
        object_start: fn _ -> [] end,
        object_push: fn key, value, pairs -> [{key, value} | pairs] end,
        object_finish: fn pairs, old -> {{pairs |> Enum.reverse()}, old} end,
        null: nil
      )

    value
  end
end
