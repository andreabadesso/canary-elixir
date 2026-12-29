defmodule AtlasTest do
  # Not beside the others: it shares an atlas of its own with everybody.
  use ExUnit.Case
  alias Atlas.{Baker, Grid, Link, Lore, Queue}

  # Two islands and a cellar, drawn by hand. `.` floor, `+` door, `~` avoid, `p` a
  # protected floor, anything else a wall. The first tile is {100, 200, 6}.
  @floors [
    # z 6: a loft above the house, where the stairs come up
    """
    ..........

    """,
    # z 7: a house with a door; east of the water, the other island
    """
    ..........          .....
    ..######..          .....
    ..#....#..          .....
    ..#....+..          .....
    ..######..          .....
    ....~.....          .....
    """,
    # z 8: a cellar with two rooms that do not touch
    """
    ....  ....
    ....  ....
    """
  ]
  @x0 100
  @y0 200
  # Wider than one block of the grid, and not a multiple of it.
  @width 70
  @height 40

  defp tile(?.), do: 1
  defp tile(?+), do: 2
  defp tile(?~), do: 3
  defp tile(?p), do: 5
  defp tile(_), do: 0

  defp at({x, y, z}), do: {[{"x", x}, {"y", y}, {"z", z}]}

  defp link(kind, at, to, more \\ []), do: {[{"kind", kind}, {"at", at(at)}, {"to", at(to)} | more]}

  defp world(links) do
    cells =
      for floor <- @floors, rows = String.split(floor, "\n"), y <- 0..(@height - 1), into: <<>> do
        row = for <<c <- Enum.at(rows, y, "")>>, into: <<>>, do: <<tile(c)>>
        row <> :binary.copy(<<0>>, @width - byte_size(row))
      end

    # The grid starts at floor 0, so the three floors are 0, 1 and 2 here.
    world =
      {[
         {"x0", @x0},
         {"y0", @y0},
         {"width", @width},
         {"height", @height},
         {"floors", 3},
         {"links", links},
         {"doors", {[{"107,203,1", 1629}]}},
         {"towns",
          [
            {[{"id", 1}, {"name", "Ab'Dorf"}, {"temple", at({100, 200, 1})}]},
            {[{"id", 2}, {"name", "Port West"}, {"temple", at({122, 202, 1})}]}
          ]},
         {"npcs",
          [{[{"name", "Captain Ann"}, {"at", at({109, 200, 1})}]}, {[{"name", "Ann"}, {"at", at({122, 202, 1})}]}]},
         {"spawns",
          for(
            {name, at} <- [
              {"Rat", {100, 200, 2}},
              {"Rat", {101, 200, 2}},
              {"Rat", {102, 201, 2}},
              {"Bat", {103, 200, 2}},
              {"Rat", {124, 204, 1}}
            ],
            do: {[{"name", name}, {"at", at(at)}]}
          )}
       ]}

    Baker.bake(world, cells, cells, facts())
  end

  test "nobody sees over a wall, but over water and lava" do
    # Two blocks side by side and one below: ground with water, a wall and lava; only sea; only sea.
    size = %{x0: 100, y0: 200, width: 64, height: 32, floors: 2}
    ground = <<1, 0, 0, 0>> <> :binary.copy(<<0>>, 60) <> :binary.copy(<<0>>, 64 * 31)
    colors = <<24, 51, 186, 192>> <> :binary.copy(<<51>>, 60) <> :binary.copy(<<51>>, 64 * 31)
    sea = {:binary.copy(<<0>>, 64 * 32), :binary.copy(<<51>>, 64 * 32)}
    {blocks, cells} = Atlas.Grid.cut(ground <> elem(sea, 0), size, %{}, [], colors <> elem(sea, 1))
    atlas = %Atlas{grid: struct!(Atlas.Grid, Map.merge(size, %{blocks: blocks, cells: cells}))}
    sees = for x <- 100..104, do: not Atlas.opaque?(atlas, {x, 200, 0})
    assert sees == [true, true, false, true, true]
    assert for(x <- 100..103, do: Atlas.cell(atlas, {x, 200, 0})) == [:walkable, :blocked, :blocked, :blocked]
    refute Atlas.opaque?(atlas, {140, 210, 0}) or Atlas.opaque?(atlas, {100, 200, 1})
    assert Atlas.opaque?(atlas, {99, 200, 0})
    # The empty one, the ground, and one for all that is only sea.
    assert byte_size(cells) == 3 * 1024
  end

  defp facts do
    shop = fn rows -> for {id, side, price} <- rows, do: {[{"id", id}, {"name", "x"}, {side, price}]} end
    npc = fn rows -> {[{"role", "normal"}, {"shop", shop.(rows)}, {"keywords", ["job"]}]} end
    loot = fn rows -> for {id, chance} <- rows, do: {[{"id", id}, {"name", "x"}, {"chance", chance}, {"max", 1}]} end

    monster = fn name, exp, rows ->
      {[{"name", name}, {"exp", exp}, {"hostile", exp > 0}, {"elements", []}, {"loot", loot.(rows)}]}
    end

    %{
      items:
        {[{"9", "ruby"}, {"10", "Mana Potion"}, {"11", "strong mana potion"}, {"12", "mana potion"}, {"13", "sword"}]},
      knowledge:
        {[
           {"npcs",
            {[
               {"Zoe", npc.([{10, "buy", 50}, {13, "sell", 5}])},
               {"Abe", npc.([{10, "buy", 50}, {10, "buy", 40}, {13, "sell", 8}])}
             ]}},
           {"foods", [13]},
           {"spells",
            [{[{"name", "Light"}, {"words", "utevo lux"}, {"level", 8}, {"mana", 20}, {"vocations", ["Druid"]}]}]}
         ]},
      bestiary: [monster.("Rat", 5, [{13, 500}]), monster.("Bat", 10, [{13, 1000}, {9, 1}]), monster.("Deer", 0, [])]
    }
  end

  @boat [{"npc", "Captain Ann"}, {"keyword", "west"}, {"cost", 50}]
  setup_all do
    links = [
      link("npc", {109, 200, 1}, {120, 200, 1}, @boat),
      link("step", {109, 205, 1}, {100, 200, 2}),
      link("rope", {103, 201, 2}, {104, 200, 1}),
      link("shovel", {101, 205, 1}, {106, 200, 2}),
      link("ladder", {104, 202, 1}, {104, 200, 0}, [{"itemId", 1948}])
    ]

    %{atlas: world(links)}
  end

  defp cost(route), do: route && route.cost

  test "walks straight, and around what blocks", %{atlas: atlas} do
    route = Atlas.route(atlas, {100, 200, 1}, {109, 200, 1})
    assert %{steps: 9, cost: 90, fares: 0, boats: []} = route
    assert [%{directions: [1, 1, 1, 1, 1, 1, 1, 1, 1], from: {100, 200, 1}, to: {109, 200, 1}}] = route.legs
    assert hd(route.path) == {100, 200, 1} and List.last(route.path) == {109, 200, 1}

    around = Atlas.route(atlas, {102, 200, 1}, {102, 205, 1})
    assert Enum.all?(around.path, &(Atlas.cell(atlas, &1) != :blocked))
    assert around.steps > 5
  end

  test "opens a door before the step through it", %{atlas: atlas} do
    route = Atlas.route(atlas, {108, 203, 1}, {105, 203, 1})
    assert [%{directions: [], door: {107, 203, 1}}, %{directions: [3, 3, 3], door: nil}] = route.legs
    assert route.cost == 30 + 15
    assert Atlas.door_item(atlas, {107, 203, 1}) == 1629
  end

  test "pays dearly for what hurts", %{atlas: atlas} do
    assert cost(Atlas.route(atlas, {103, 205, 1}, {104, 205, 1})) == 310
  end

  test "takes the stairs, and climbs back with a rope", %{atlas: atlas} do
    down = Atlas.route(atlas, {109, 204, 1}, {101, 200, 2})
    assert [%{directions: [2], link: %Link{kind: :step, to: {100, 200, 2}}}, %{directions: [1]}] = down.legs

    up = Atlas.route(atlas, {101, 200, 2}, {104, 200, 1})
    assert List.last(up.legs).link.kind == :rope
    assert Atlas.route(atlas, {101, 200, 2}, {104, 200, 1}, rope: false) == nil
  end

  test "digs only with a shovel", %{atlas: atlas} do
    assert Atlas.route(atlas, {100, 204, 1}, {107, 200, 2}).legs |> hd() |> Map.fetch!(:link) |> Map.fetch!(:kind) ==
             :shovel

    assert Atlas.route(atlas, {100, 204, 1}, {107, 200, 2}, shovel: false) == nil
  end

  test "leaves alone what let nobody through", %{atlas: atlas} do
    # The stairs are the only way down without a shovel.
    down = &Atlas.route(atlas, {109, 204, 1}, {101, 200, 2}, closed: &1)
    assert down.([{1, 1, 1}, {101, 205, 1}]).cost == down.([]).cost
    assert down.([{109, 205, 1}]) == nil
    assert Atlas.route(atlas, {103, 202, 1}, {104, 200, 0}, closed: [{104, 202, 1}]) == nil
    assert Atlas.route(atlas, {104, 202, 1}, {104, 200, 0}, closed: [{104, 202, 1}]) == nil
    assert Atlas.route(atlas, {101, 200, 2}, {104, 200, 1}, closed: [{103, 201, 2}]) == nil
    # The captain stands where he stood.
    assert Atlas.route(atlas, {105, 200, 1}, {121, 200, 1}, gold: 50, closed: [{109, 200, 1}])
  end

  test "takes the other hole when one is closed" do
    [near, far] = [{102, 200, 1}, {109, 205, 1}]
    atlas = world([link("step", near, {100, 200, 2}), link("step", far, {101, 200, 2})])
    through = fn closed -> Atlas.route(atlas, {101, 200, 1}, {102, 200, 2}, closed: closed).legs |> hd() end
    assert through.([]).link.at == near
    assert through.([near]).link.at == far
    # Nor does it walk over the closed one.
    refute near in Atlas.route(atlas, {101, 200, 1}, {102, 200, 2}, closed: [near]).path
    assert Atlas.route(atlas, {101, 200, 1}, {102, 200, 2}, closed: [near, far]) == nil
  end

  test "uses a ladder from next to it, or from on it", %{atlas: atlas} do
    assert cost(Atlas.route(atlas, {103, 202, 1}, {104, 200, 0})) == 30
    assert cost(Atlas.route(atlas, {104, 202, 1}, {104, 200, 0})) == 30
  end

  test "sails for who can pay", %{atlas: atlas} do
    route = Atlas.route(atlas, {105, 200, 1}, {121, 200, 1}, gold: 50)
    assert %{fares: 50, boats: ["Captain Ann -> west"]} = route
    # Two steps to where the captain hears, the crossing, one step on the other side.
    assert route.cost == 20 + 400 + 10
    assert Atlas.route(atlas, {105, 200, 1}, {121, 200, 1}, gold: 49) == nil
  end

  test "leaves out captains who ask for a quest" do
    atlas = world([link("npc", {109, 200, 1}, {120, 200, 1}, [{"quest", "The New Frontier"} | @boat])])
    assert Atlas.route(atlas, {105, 200, 1}, {121, 200, 1}, gold: 50)
    assert Atlas.route(atlas, {105, 200, 1}, {121, 200, 1}, gold: 50, quests: false) == nil
  end

  test "stairs win over a hole on the same tile, whatever their order" do
    for links <- [["step", "grate"], ["grate", "step"]] do
      atlas = world(Enum.map(links, &link(&1, {105, 200, 1}, {100, 200, 2})))
      assert Atlas.link(atlas, {105, 200, 1}).kind == :step
    end
  end

  test "goes around people, but not around the goal", %{atlas: atlas} do
    wall = for y <- 200..205, y != 204, do: {101, y, 1}
    route = Atlas.route(atlas, {100, 200, 1}, {109, 200, 1}, occupied: MapSet.new([{109, 200, 1} | wall]))
    assert {101, 204, 1} in route.path
    assert Atlas.route(atlas, {100, 200, 1}, {109, 200, 1}, occupied: MapSet.new([{101, 204, 1} | wall])) == nil
  end

  test "stops within reach, gives up at the limit and knows the edge of the map", %{atlas: atlas} do
    assert List.last(Atlas.route(atlas, {100, 200, 1}, {109, 200, 1}, reach: 3).path) == {106, 200, 1}
    assert %{steps: 0, legs: [], path: [{100, 200, 1}]} = Atlas.route(atlas, {100, 200, 1}, {101, 200, 1}, reach: 1)
    assert Atlas.route(atlas, {100, 200, 1}, {109, 200, 1}, limit: 3) == nil
    assert Atlas.route(atlas, {1, 1, 1}, {109, 200, 1}) == nil
    assert Atlas.route(atlas, {100, 200, 1}, {109, 200, 9}) == nil
  end

  test "routes cross the blocks of the grid, step by step" do
    # Nothing but floor, 70 wide: every tile of the way is next to the one before.
    size = %{x0: 0, y0: 0, width: 70, height: 40, floors: 1}
    {blocks, cells} = Grid.cut(:binary.copy(<<1>>, 70 * 40), size)
    grid = struct!(Grid, Map.merge(size, %{blocks: blocks, cells: cells}))

    assert for(x <- [0, 31, 32, 69], y <- [0, 31, 32, 39], do: Grid.cell(grid, Grid.id(grid, {x, y, 0}))) |> Enum.uniq() ==
             [1]

    assert Grid.id(grid, {70, 0, 0}) == -1 and Grid.id(grid, {0, 40, 0}) == -1 and Grid.id(grid, {-1, 0, 0}) == -1
    for at <- [{0, 0, 0}, {69, 39, 0}, {31, 32, 0}], do: assert(Grid.position(grid, Grid.id(grid, at)) == at)
  end

  test "a floor comes back as it went in", %{atlas: atlas} do
    floor = Grid.floor(atlas.grid, 1)
    assert byte_size(floor) == @width * @height
    assert binary_part(floor, 3 * @width, 10) == <<1, 1, 0, 1, 1, 1, 1, 2, 1, 1>>
  end

  test "survives being saved, and is shared", %{atlas: atlas} do
    directory = Path.join(System.tmp_dir!(), "atlas-#{System.unique_integer([:positive])}")
    on_exit(fn -> File.rm_rf!(directory) end)
    Atlas.save(atlas, directory)
    assert Atlas.load(directory) == atlas
    Atlas.share(atlas)
    assert Task.await(Task.async(fn -> cost(Atlas.route(Atlas.shared(), {100, 200, 1}, {109, 200, 1})) end)) == 90
  end

  test "finds towns however they are written, and describes places", %{atlas: atlas} do
    assert %{id: 1} = Atlas.town(atlas, "ab dorf")
    assert %{id: 2} = Atlas.town(atlas, "PORT-WEST")
    assert Atlas.town(atlas, "Atlantis") == nil
    assert Atlas.describe(atlas, {101, 201, 2}) == "central Ab'Dorf, 5 floors up"
    assert Atlas.describe(atlas, {122, 232, 1}) == "30 tiles south of Port West, 6 floors up"
  end

  test "finds people, closest first, and Rashid by the day", %{atlas: atlas} do
    assert ["Ann", "Captain Ann"] = Atlas.find_npcs(atlas, "ann", {121, 202, 1}) |> Enum.map(& &1.name)
    assert [%{distance: 0}, %{distance: 0}] = Atlas.find_npcs(atlas, "ANN")
    assert [%{at: {32207, 31155, 7}}] = Atlas.find_npcs(atlas, "rashid", nil, ~D[2026-12-28])
  end

  test "knows where monsters live", %{atlas: atlas} do
    assert [%{at: {101, 200, 2}, count: 3, others: %{"Bat" => 1}}, %{count: 1}] = Atlas.hunting_grounds(atlas, "RAT")
    assert Atlas.hunting_grounds(atlas, "dragon") == []
    assert [{"Rat", {100, 200, 2}}, {"Rat", {101, 200, 2}}] = Atlas.spawns_near(atlas, {100, 200, 2}, 1)
  end

  test "names of items are found exact first, then in part", %{atlas: %{lore: lore}} do
    assert Lore.item_ids(lore, " MANA potions ") == [10, 12]
    assert Lore.item_ids(lore, "rubies") == [9]
    assert Lore.item_ids(lore, "strong") == [11]
    assert Lore.item_ids(lore, "268") == [268] and Lore.item_ids(lore, 268) == [268]
    assert Lore.item_ids(lore, "nothing") == []
    assert Lore.item_name(lore, 9) == "ruby" and Lore.item_name(lore, 77) == "item 77"
  end

  test "knows who sells, who buys and who drops", %{atlas: %{lore: lore}} do
    # Between equals, in the order of the file: Zoe comes before Abe.
    assert [{"Abe", 40}, {"Zoe", 50}, {"Abe", 50}] = Lore.sellers(lore, 10) |> Enum.map(&{&1.npc, &1.price})
    assert [{"Abe", 8}, {"Zoe", 5}] = Lore.buyers(lore, 13) |> Enum.map(&{&1.npc, &1.price})
    assert Lore.sellers(lore, 13) == []
    assert [%{monster: "Bat", chance: 1.0}, %{monster: "Rat", chance: 0.5}] = Lore.dropped_by(lore, 13)
    assert Lore.threat(lore, "bat") == 10 and Lore.threat(lore, "Deer") == 0 and Lore.threat(lore, "x") == 0
  end

  test "hears spells and knows who may cast them", %{atlas: %{lore: lore}} do
    assert Lore.spell?(lore, "Utevo Lux") and Lore.spell?(lore, "utevo lux \"now")
    refute Lore.spell?(lore, "utevo luxury")
    assert [%{name: "Light"}] = Lore.spells_for(lore, "druid", 8)
    assert Lore.spells_for(lore, "druid", 7) == [] and Lore.spells_for(lore, "knight", 8) == []
  end

  test "the queue answers the cheapest, and the first of equals" do
    queue =
      Enum.reduce([{20, :a}, {10, :b}, {20, :c}, {5, :d}], Queue.new(), fn {cost, id}, queue ->
        Queue.push(queue, cost, id)
      end)

    {:d, queue} = Queue.pop(queue)
    # Something cheaper than what was just answered may still come.
    {:e, queue} = Queue.pop(Queue.push(queue, 5, :e))
    {:b, queue} = Queue.pop(queue)
    {:a, queue} = Queue.pop(Queue.push(queue, 20, :f))
    {:c, queue} = Queue.pop(queue)
    {:f, queue} = Queue.pop(queue)
    assert Queue.pop(queue) == :empty
  end
end
