defmodule Agents.WalkTest do
  use ExUnit.Case
  import Eventually
  alias Agents.{Acts, Body, Club, Guide, Hunt, Shop, Spear, Spot, Tidy, Walk}

  @name "Zeca Trovao"
  setup_all do: FakeAtlas.share()

  setup context do
    gateway = FakeGateway.start(%{"bridge" => fn _ -> %{commands: []} end})
    start_supervised!({Finch, name: Agents.Http})
    start_supervised!({Registry, keys: :unique, name: Agents.Names})
    start_supervised!({Task.Supervisor, name: Agents.Tasks})
    start_supervised!({Guide, []})
    start_supervised!({Agents.Link, key: "k", gateway: gateway.url})
    start_supervised!({Body, name: @name})

    world =
      start_supervised!({FakeWorld, friar: FakeWorld.body(@name, 8, "Knight"), creatures: context[:creatures] || []})

    until("the character", fn -> Body.state(@name) end)
    %{world: world}
  end

  @merchant %{"id" => 800, "kind" => "npc", "name" => "Xodet", "x" => 96, "y" => 100, "z" => 7}
  defp at(world), do: FakeWorld.body(world, @name)["pos"] |> Agents.Spot.at()

  test "walks to a place, and to within reach of one", %{world: world} do
    assert Walk.to(@name, {110, 105, 7}) == :ok
    assert at(world) == {110, 105, 7}
    assert Walk.to(@name, {120, 105, 7}, reach: 3) == :ok
    assert Agents.Spot.distance(at(world), {120, 105, 7}) <= 3
    assert Walk.to(@name, {500, 105, 7}) == {:error, :no_way}
    assert Walk.to(@name, fn -> nil end) == {:error, "lost sight of the destination"}
  end

  test "gives up when it takes too long" do
    assert Walk.to(@name, {120, 105, 7}, timeout: 200) == {:error, "the walk took too long"}
  end

  test "goes on after being pushed aside", %{world: world} do
    walk = Task.async(fn -> Walk.to(@name, {120, 100, 7}) end)
    until("the start", fn -> at(world) != {100, 100, 7} end)

    FakeWorld.change(
      world,
      @name,
      &%{&1 | "pos" => %{"x" => 104, "y" => 110, "z" => 7}, "path" => [], "walking" => false}
    )

    assert Task.await(walk, 15_000) == :ok
    assert at(world) == {120, 100, 7}
  end

  test "stops on the way when told so, or when it is stopped", %{world: world} do
    assert Walk.to(@name, {125, 100, 7}, until: &(&1["pos"]["x"] >= 110)) == :halted
    {x, _, _} = at(world)
    assert x in 110..124
    until("standing", fn -> FakeWorld.body(world, @name)["path"] == [] end)
    assert elem(at(world), 0) <= x + 2
    walk = spawn(fn -> Walk.to(@name, {100, 100, 7}) end)
    until("the way back", fn -> elem(at(world), 0) < x end)
    Process.exit(walk, :kill)
    Acts.stop(@name)
    until("standing again", fn -> FakeWorld.body(world, @name)["path"] == [] end)
  end

  test "stands still when whoever walked it falls", %{world: world} do
    falls = fn me -> if me["pos"]["x"] >= 105, do: exit(:fell), else: false end
    walk = Task.Supervisor.async_nolink(Agents.Tasks, fn -> Walk.to(@name, {125, 100, 7}, until: falls) end)
    assert {:exit, :fell} = Task.yield(walk, 5_000)
    until("standing", fn -> FakeWorld.body(world, @name)["path"] == [] end)
    assert elem(at(world), 0) in 105..124
  end

  test "goes another way when a passage lets nobody through", %{world: world} do
    place = fn x ->
      FakeWorld.change(world, @name, &%{&1 | "pos" => %{"x" => x, "y" => 92, "z" => 6}, "path" => []})
      until("the loft", fn -> Agents.Spot.at(Body.see(@name)["pos"]) == {x, 92, 6} end)
    end

    tries = fn -> length(FakeWorld.did(world, "use")) end
    grate = {105, 92, 6}
    place.(103)
    assert hd(Guide.route({103, 92, 6}, {108, 92, 6}).legs).link.at == grate
    assert Walk.to(@name, {108, 92, 6}) == :ok
    assert {at(world), tries.(), Body.see(@name)["closed"]} == {{108, 92, 6}, 3, [grate]}

    # It remembers.
    place.(103)
    assert Walk.to(@name, {108, 92, 6}) == :ok
    assert tries.() == 3
    Body.passed(@name, grate)
    assert Body.see(@name)["closed"] == []
  end

  test "tries a closed passage again when there is no other, but not forever", %{world: world} do
    FakeWorld.change(world, @name, &%{&1 | "pos" => %{"x" => 111, "y" => 92, "z" => 6}})
    until("the loft", fn -> Body.see(@name)["pos"]["z"] == 6 end)
    assert Walk.to(@name, {116, 92, 6}) == {:error, :blocked}
    assert Body.see(@name)["closed"] == [{112, 92, 6}]
    assert length(FakeWorld.did(world, "use")) in 8..15
  end

  # How often the whole way was searched for meanwhile.
  defp plans(walk) do
    :erlang.trace_pattern({Agents.Way, :plan, 4}, true, [:call_count])
    result = walk.()
    {:call_count, count} = :erlang.trace_info({Agents.Way, :plan, 4}, :call_count)
    :erlang.trace_pattern({Agents.Way, :plan, 4}, false, [:call_count])
    {result, count}
  end

  @tag creatures: for(x <- [104, 108, 112, 116, 121, 125], do: FakeWorld.person("Parado #{x}", {x, 100}))
  test "plans the way once, however many stand on it", %{world: world} do
    walk = Task.async(fn -> Walk.to(@name, {128, 100, 7}) end)
    # Pushed aside, too.
    until("half of it", fn -> elem(at(world), 0) >= 113 end)
    FakeWorld.change(world, @name, &%{&1 | "pos" => %{&1["pos"] | "y" => 104}, "path" => []})
    assert plans(fn -> Task.await(walk, 60_000) end) == {:ok, 0}
    assert at(world) == {128, 100, 7}

    place = fn ->
      FakeWorld.change(world, @name, &%{&1 | "pos" => %{"x" => 100, "y" => 100, "z" => 7}, "path" => []})
    end

    place.()
    until("the start", fn -> Agents.Spot.at(Body.see(@name)["pos"]) == {100, 100, 7} end)
    assert plans(fn -> Walk.to(@name, {128, 100, 7}) end) == {:ok, 1}
  end

  @tag creatures: [FakeWorld.person("Parado", {130, 128})]
  test "a way that somebody blocks for good ends the walk", %{world: world} do
    FakeWorld.change(world, @name, &%{&1 | "pos" => %{"x" => 127, "y" => 128, "z" => 7}})
    until("the door", fn -> Body.see(@name)["pos"]["x"] == 127 end)
    assert plans(fn -> Walk.to(@name, {133, 128, 7}) end) == {{:error, :blocked}, 1}
    assert at(world) == {129, 128, 7}
  end

  test "goes back to where one can pass when two meet in a narrow way", %{world: world} do
    # The door is the only narrow place: beside it there is room.
    assert Guide.aside({129, 128, 7}, []) == []
    assert [step] = Guide.aside({130, 128, 7}, [{131, 128, 7}])
    assert {-1, _} = Atlas.Route.move(step)
    # With somebody on every tile around there is nowhere to go.
    around = for x <- 129..131, y <- 127..129, do: {x, y, 7}
    assert Guide.aside({130, 128, 7}, around) == nil

    FakeWorld.change(world, &%{&1 | creatures: [FakeWorld.person("Ana", {131, 128})]})
    FakeWorld.change(world, @name, &%{&1 | "pos" => %{"x" => 130, "y" => 128, "z" => 7}})
    until("Ana", fn -> Body.see(@name)["pos"]["x"] == 130 and Body.see(@name)["creatures"] != [] end)
    walk = Task.async(fn -> Walk.to(@name, {131, 128, 7}, reach: 0, timeout: 40_000) end)
    until("a step back", 15_000, fn -> elem(at(world), 0) == 129 end)
    FakeWorld.change(world, &%{&1 | creatures: []})
    assert Task.await(walk, 45_000) == :ok
    assert at(world) == {131, 128, 7}
  end

  test "two who take turns in standing in the way do not keep it for ever", %{world: world} do
    FakeWorld.change(world, @name, &%{&1 | "pos" => %{"x" => 127, "y" => 128, "z" => 7}})
    until("the door", fn -> Body.see(@name)["pos"]["x"] == 127 end)

    turns = fn turns, at ->
      FakeWorld.change(world, &%{&1 | creatures: [FakeWorld.person("Ana", at), FakeWorld.person("Bia", {130, 128})]})
      Process.sleep(700)
      turns.(turns, if(at == {129, 128}, do: {129, 127}, else: {129, 128}))
    end

    both = Task.Supervisor.async_nolink(Agents.Tasks, fn -> turns.(turns, {129, 128}) end)
    walk = Task.async(fn -> Walk.to(@name, {133, 128, 7}) end)
    assert Task.await(walk, 55_000) == {:error, :blocked}
    Task.Supervisor.terminate_child(Agents.Tasks, both.pid)
  end

  @tag creatures: [%{FakeWorld.rat(1, {130, 128}) | "name" => "Deer"}]
  test "a tame animal that lies in a narrow way does not hold anybody for ever", %{world: world} do
    refute Guide.hostile?("Deer")
    FakeWorld.change(world, @name, &%{&1 | "pos" => %{"x" => 127, "y" => 128, "z" => 7}})
    until("the door", fn -> Body.see(@name)["pos"]["x"] == 127 end)
    walk = Task.async(fn -> Walk.to(@name, {133, 128, 7}) end)
    Process.sleep(700)
    # Given a moment to step aside first.
    assert FakeWorld.did(world, "attack") == []
    assert Task.await(walk, 40_000) == :ok
    assert at(world) == {133, 128, 7}
  end

  test "whoever follows somebody goes where they are now", %{world: world} do
    goal = :counters.new(2, [])
    put = fn {x, y} -> :counters.put(goal, 1, x) && :counters.put(goal, 2, y) end
    put.({120, 100})
    walk = Task.async(fn -> Walk.to(@name, fn -> {:counters.get(goal, 1), :counters.get(goal, 2), 7} end) end)
    until("the start", fn -> elem(at(world), 0) >= 104 end)
    # They go the other way, and somebody stops the walk.
    put.({104, 120})
    {x, y, _} = at(world)
    FakeWorld.change(world, &%{&1 | creatures: [FakeWorld.person("Parado", {x + 2, y})]})
    assert Task.await(walk, 30_000) == :ok
    assert at(world) == {104, 120, 7}
    # Not by way of the place where they were.
    refute Enum.any?(FakeWorld.did(world, "walk"), &(length(&1["args"]["dirs"]) > 40))
  end

  test "a passage that closed on the way is not entered again", %{world: world} do
    FakeWorld.change(world, @name, &%{&1 | "pos" => %{"x" => 100, "y" => 92, "z" => 6}})
    until("the loft", fn -> Body.see(@name)["pos"]["z"] == 6 end)
    grate = {105, 92, 6}
    walk = Task.async(fn -> Walk.to(@name, {108, 92, 6}) end)
    until("the first step", fn -> elem(at(world), 0) >= 101 end)
    for _ <- 1..3, do: Body.stumbled(@name, grate)
    # Something stops it, and it looks at the way again.
    {x, y, _} = at(world)
    FakeWorld.change(world, @name, &%{&1 | "pos" => %{"x" => max(x - 1, 100), "y" => y + 1, "z" => 6}, "path" => []})
    assert Task.await(walk, 30_000) == :ok
    assert FakeWorld.did(world, "use") == []
  end

  @tag creatures: [FakeWorld.person("Parado", {110, 100})]
  test "walks around somebody who does not move", %{world: world} do
    assert Walk.to(@name, {120, 100, 7}) == :ok
    assert at(world) == {120, 100, 7}
    assert FakeWorld.did(world, "attack") == []
  end

  @tag creatures: [FakeWorld.person("Parado", {118, 100})]
  test "stops beside somebody who has the last place", %{world: world} do
    assert Walk.to(@name, {120, 100, 7}, reach: 2) == :ok
    assert Agents.Spot.distance(at(world), {120, 100, 7}) <= 2
    assert at(world) != {118, 100, 7}
  end

  @tag creatures: [FakeWorld.rat(6, {130, 128})]
  test "fights a rat in the only door instead of searching the world for another", %{world: world} do
    FakeWorld.change(world, @name, &%{&1 | "pos" => %{"x" => 127, "y" => 128, "z" => 7}})
    until("the door", fn -> at(world) == {127, 128, 7} and Body.see(@name)["pos"]["x"] == 127 end)
    :erlang.trace(Process.whereis(Guide), true, [:receive])
    assert Walk.to(@name, {133, 128, 7}) == :ok
    assert FakeWorld.did(world, "attack") != []
    refute_received {:trace, _, :receive, {:"$gen_call", _, :take}}
  end

  @tag creatures: [FakeWorld.rat(5, {104, 100})]
  test "ends with the character", %{world: world} do
    walk = Task.Supervisor.async_nolink(Agents.Tasks, fn -> Walk.to(@name, {125, 100, 7}) end)
    until("the start", fn -> at(world) != {100, 100, 7} end)
    FakeWorld.die(world, @name)
    assert {:exit, {:shutdown, :gone}} = Task.yield(walk, 5_000)
    assert Body.order(@name, "stop") == {:error, "Zeca Trovao is not in the world"}
  end

  test "sells and buys, and takes what fits", %{world: world} do
    FakeWorld.change(world, @name, &%{&1 | "bag" => %{3264 => 2}})
    Body.look_in_bags(@name)

    FakeWorld.change(world, &%{&1 | creatures: [@merchant]})

    assert Shop.sell(@name, "Xodet", ["sword"]) == :ok
    assert [%{"args" => %{"id" => 3264, "count" => 2}}] = FakeWorld.did(world, "sell")
    assert Shop.buy(@name, "Xodet", "health potion", 3) == :ok
    assert Acts.count(Body.see(@name), "health potion") == 3
    assert {:error, _} = Shop.buy(@name, "Xodet", "sword", 1)
    # To the next merchant, not back to where the last one stood.
    assert {:error, "Galuna is not here"} = Shop.buy(@name, "Galuna", "arrow", 1)
    assert Spot.distance(at(world), {112, 120, 7}) <= 3
  end

  test "a hunt goes to its place, kills what lives there and goes on", %{world: world} do
    rats = for {id, at} <- [{1, {117, 100}}, {2, {118, 107}}, {3, {113, 104}}], do: FakeWorld.rat(id, at)
    FakeWorld.change(world, &%{&1 | creatures: rats})
    hunt = Task.Supervisor.async_nolink(Agents.Tasks, fn -> Hunt.run(@name, {118, 104, 7}, 30, ["exori ico"]) end)
    until("three dead rats", 30_000, fn -> FakeWorld.body(world, @name)["exp"] == 1_045 end)
    assert Enum.any?(FakeWorld.said(world), &(&1["text"] == "exori ico"))
    # Badly hurt, with nothing to heal it and nothing to eat: it goes to town and stands there.
    FakeWorld.change(world, @name, &%{&1 | "hp" => 60, "mana" => 0, "gold" => 0})
    Process.sleep(500)
    assert Process.alive?(hunt.pid)
    # And a bag that no trip to town makes lighter ends it.
    FakeWorld.change(world, @name, &%{&1 | "hp" => 245, "cap" => 5, "bank" => 10_000})
    FakeWorld.change(world, &%{&1 | creatures: [@merchant]})
    assert {:over, "the bag is too heavy"} = Task.await(hunt, 40_000)
  end

  @druid %{"vocation" => "Druid", "level" => 14, "worn" => %{"left_hand" => "Snakebite Rod"}}

  @tag creatures: [FakeWorld.wasp(1, {130, 128}), FakeWorld.wasp(2, {131, 128})]
  test "a hunt clears a narrow way of what its rod does not hurt, and walks on", %{world: world} do
    FakeWorld.change(world, @name, &Map.merge(&1, Map.put(@druid, "pos", %{"x" => 127, "y" => 128, "z" => 7})))
    until("the rod", fn -> match?(%{"worn" => [_, _], "level" => 14}, Body.look_in_bags(@name)) end)
    Body.reflexes(@name, %{strike: true})
    hunt = Task.Supervisor.async_nolink(Agents.Tasks, fn -> Hunt.run(@name, {140, 128, 7}, 30, ["exori tera"]) end)
    until("the other side", 30_000, fn -> elem(at(world), 0) >= 136 end)
    assert Process.alive?(hunt.pid)
    assert Enum.count(FakeWorld.said(world), &(&1["text"] == "exori flam")) >= 2
    Task.Supervisor.terminate_child(Agents.Tasks, hunt.pid)
  end

  @tag creatures: [FakeWorld.wasp(1, {130, 128})]
  test "a hunt ends at once beside what nothing hurts", %{world: world} do
    druid = Map.merge(@druid, %{"level" => 13, "pos" => %{"x" => 127, "y" => 128, "z" => 7}})
    FakeWorld.change(world, @name, &Map.merge(&1, druid))
    until("the rod", fn -> match?(%{"worn" => [_, _], "level" => 13}, Body.look_in_bags(@name)) end)
    assert Hunt.run(@name, {140, 128, 7}, 30, ["exori tera"]) == {:error, {:helpless, "Wasp"}}
  end

  @tag creatures: [FakeWorld.wasp(1, {130, 128}), FakeWorld.rat(2, {129, 127})]
  test "fights whom it can hurt, and does not give up over the one beside them", %{world: world} do
    druid = Map.merge(@druid, %{"level" => 13, "pos" => %{"x" => 127, "y" => 128, "z" => 7}})
    FakeWorld.change(world, @name, &Map.merge(&1, druid))
    until("the rod", fn -> match?(%{"worn" => [_, _], "level" => 13}, Body.look_in_bags(@name)) end)
    # Only when the rat is dead there is nothing left but the wasp.
    assert Walk.to(@name, {140, 128, 7}) == {:error, :blocked}
    assert [%{"args" => %{"creature" => 2}} | _] = FakeWorld.did(world, "attack")
    refute Enum.any?(FakeWorld.did(world, "attack"), &(&1["args"]["creature"] == 1))
  end

  @tag creatures: [FakeWorld.wasp(1, {130, 128})]
  test "whoever flees from a monster goes on trying to get past it", %{world: world} do
    druid = Map.merge(@druid, %{"level" => 13, "pos" => %{"x" => 129, "y" => 128, "z" => 7}})
    FakeWorld.change(world, @name, &Map.merge(&1, druid))
    until("the rod", fn -> match?(%{"worn" => [_, _], "level" => 13}, Body.look_in_bags(@name)) end)
    assert Walk.to(@name, {140, 128, 7}) == {:error, :blocked}
    flight = Task.async(fn -> Walk.to(@name, {140, 128, 7}, fleeing: true) end)
    Process.sleep(2_500)
    # It moves at last.
    FakeWorld.change(world, &%{&1 | creatures: []})
    assert Task.await(flight, 15_000) == :ok
  end

  test "turns away from many at once while it still can, and far enough", %{world: world} do
    # One of them would have to do 25 in a second for five seconds.
    FakeWorld.change(world, @name, &%{&1 | "bag" => %{266 => 5}})
    hunt = Task.Supervisor.async_nolink(Agents.Tasks, fn -> Hunt.run(@name, {118, 104, 7}, 30, []) end)
    until("the hunting ground", 20_000, fn -> elem(at(world), 0) >= 115 end)
    Process.sleep(1_500)
    {x, y, _} = at(world)
    # Well above 45 per cent, but not for long among those.
    FakeWorld.change(world, @name, &%{&1 | "hp" => 160, "mana" => 0})
    brutes = for {id, dx} <- [{1, 1}, {2, 0}], do: Map.put(FakeWorld.brute(id, {x + dx, y + 1}), "tough", true)
    FakeWorld.change(world, &%{&1 | creatures: brutes})
    until("a safe distance", 15_000, fn -> Spot.distance(at(world), {x, y, 7}) >= 14 end)
    Task.Supervisor.terminate_child(Agents.Tasks, hunt.pid)
  end

  test "fights on among many who leave it no way out, and turns away once there is one", %{world: world} do
    FakeWorld.change(world, @name, &%{&1 | "bag" => %{266 => 5}})
    hunt = Task.Supervisor.async_nolink(Agents.Tasks, fn -> Hunt.run(@name, {118, 104, 7}, 30, []) end)
    until("the hunting ground", 20_000, fn -> elem(at(world), 0) >= 115 end)
    Process.sleep(1_500)
    {x, y, _} = at(world)
    FakeWorld.change(world, @name, &%{&1 | "hp" => 160, "mana" => 0})
    around = for dx <- -1..1, dy <- -1..1, {dx, dy} != {0, 0}, do: {x + dx, y + dy}
    brutes = for {spot, id} <- Enum.with_index(around, 1), do: Map.put(FakeWorld.brute(id, spot), "tough", true)
    FakeWorld.change(world, &%{&1 | creatures: brutes})
    until("a fight", fn -> Body.see(@name)["target"] != nil end)
    before = length(FakeWorld.did(world, "stop"))
    Process.sleep(3_000)
    assert length(FakeWorld.did(world, "stop")) == before
    assert at(world) == {x, y, 7}
    FakeWorld.change(world, &%{&1 | creatures: Enum.take(brutes, 2)})
    until("a safe distance", 15_000, fn -> Spot.distance(at(world), {x, y, 7}) >= 14 end)
    Task.Supervisor.terminate_child(Agents.Tasks, hunt.pid)
  end

  test "buys potions when there are none left, and throws away what nobody buys", %{world: world} do
    FakeWorld.change(world, &%{&1 | creatures: [@merchant]})
    FakeWorld.change(world, @name, &%{&1 | "bag" => %{6526 => 100, 3577 => 5}, "gold" => 1_000})
    hunt = Task.Supervisor.async_nolink(Agents.Tasks, fn -> Hunt.run(@name, {118, 104, 7}, 30, []) end)
    until("potions", 20_000, fn -> FakeWorld.body(world, @name)["bag"][266] == 8 end)
    assert %{6526 => 0} = FakeWorld.body(world, @name)["bag"]
    until("the hunting ground", 30_000, fn -> elem(at(world), 0) >= 115 end)
    # On the hunt, too, once there is a full stack of it, but not with every kill.
    FakeWorld.change(world, @name, &put_in(&1["bag"][6526], 99))
    Process.sleep(6_000)
    assert FakeWorld.body(world, @name)["bag"][6526] == 99
    FakeWorld.change(world, @name, &put_in(&1["bag"][6526], 100))
    until("a tidy bag", 20_000, fn -> FakeWorld.body(world, @name)["bag"][6526] == 0 end)
    Task.Supervisor.terminate_child(Agents.Tasks, hunt.pid)
  end

  test "throws down the meat that is too much, and nothing else", %{world: world} do
    FakeWorld.change(world, @name, &%{&1 | "bag" => %{3577 => 60, 268 => 4}})
    until("the meat", fn -> Acts.count(Body.look_in_bags(@name), 3577) == 60 end)
    assert Tidy.untidy?(Body.see(@name))
    assert Acts.count(Tidy.tidy(@name), 3577) == 15
    refute Tidy.untidy?(Body.see(@name))
    assert FakeWorld.body(world, @name)["bag"][268] == 4
  end

  test "sells to the merchant of that name, not to somebody whose name has it in it", %{world: world} do
    FakeAtlas.share(people: [{"Luna", nil, {118, 126, 7}}])
    on_exit(fn -> FakeAtlas.share() end)
    # Galuna is nearer, and in view.
    person = fn id, name, x, y -> %{@merchant | "id" => id, "name" => name, "x" => x, "y" => y} end
    FakeWorld.change(world, &%{&1 | creatures: [person.(801, "Galuna", 112, 120), person.(802, "Luna", 118, 126)]})
    FakeWorld.change(world, @name, &%{&1 | "bag" => %{3264 => 3}, "pos" => %{"x" => 111, "y" => 119, "z" => 7}})
    until("the sword", fn -> Acts.count(Body.look_in_bags(@name), 3264) == 3 end)
    Shop.sell(@name, "Luna", ["sword"])
    assert Spot.distance(at(world), {118, 126, 7}) <= 3
    # Where there is no other, part of the name will do.
    FakeAtlas.share()
    FakeWorld.change(world, &%{&1 | creatures: [person.(801, "Galuna", 112, 120)]})
    until("Galuna alone", fn -> match?([%{"id" => 801}], Body.see(@name)["creatures"]) end)
    Shop.sell(@name, "Luna", ["sword"])
    assert Spot.distance(at(world), {112, 120, 7}) <= 3
  end

  test "makes room for gold in a full bag, by the tokens first and by the fewest flasks", %{world: world} do
    # Tokens of another kind are worth something.
    full = %{6526 => 7, 22722 => 5, 283 => 3, 284 => 9}
    FakeWorld.change(world, @name, &Map.merge(&1, %{"bag" => full, "slots" => 4}))
    until("the bag", fn -> Tidy.full?(Body.look_in_bags(@name)) end)
    assert Tidy.untidy?(Body.see(@name))
    refute Tidy.full?(Tidy.tidy(@name))
    assert %{6526 => 0, 22722 => 5, 283 => 3, 284 => 9} = FakeWorld.body(world, @name)["bag"]
    refute Tidy.untidy?(Body.see(@name))

    FakeWorld.change(world, @name, &Map.put(&1, "slots", 3))
    refute Tidy.full?(Tidy.tidy(@name))
    assert %{22722 => 5, 283 => 0, 284 => 9} = FakeWorld.body(world, @name)["bag"]

    # Full stacks of gold become platinum.
    FakeWorld.change(world, @name, &Map.merge(&1, %{"bag" => %{3031 => 100, 284 => 9}, "slots" => 2}))
    Tidy.tidy(@name)
    assert %{3031 => 0, 3035 => 1, 284 => 0} = FakeWorld.body(world, @name)["bag"]

    # Gold that can grow needs no free slot.
    FakeWorld.change(world, @name, &Map.merge(&1, %{"bag" => %{3031 => 50, 284 => 9}, "slots" => 2}))
    Body.look_in_bags(@name)
    refute Tidy.closed?(Body.see(@name))
    refute Tidy.untidy?(Body.see(@name))
  end

  test "does not go from merchant to merchant when there is no place for what they sell", %{world: world} do
    FakeWorld.change(world, &%{&1 | creatures: [@merchant]})
    full = %{"bag" => %{3577 => 5, 3457 => 1}, "slots" => 2, "gold" => 900}
    FakeWorld.change(world, @name, &Map.merge(&1, full))
    hunt = Task.Supervisor.async_nolink(Agents.Tasks, fn -> Hunt.run(@name, {118, 104, 7}, 30, []) end)
    until("the hunting ground", 30_000, fn -> elem(at(world), 0) >= 115 end)
    # Meat fits on the meat it has.
    assert [%{"args" => %{"id" => 3577}}] = FakeWorld.did(world, "buy")
    Task.Supervisor.terminate_child(Agents.Tasks, hunt.pid)
  end

  test "goes to town once when the bag is full of things to sell", %{world: world} do
    FakeWorld.change(world, &%{&1 | creatures: [@merchant]})
    bag = %{266 => 5, 3577 => 5, 3264 => 1}
    FakeWorld.change(world, @name, &Map.merge(&1, %{"bag" => bag, "slots" => 3}))
    hunt = Task.Supervisor.async_nolink(Agents.Tasks, fn -> Hunt.run(@name, {118, 104, 7}, 30, []) end)
    until("the sale", 20_000, fn -> FakeWorld.body(world, @name)["bag"][3264] == 0 end)
    until("the hunting ground", 30_000, fn -> elem(at(world), 0) >= 115 end)
    # Full again, but it was there already.
    FakeWorld.change(world, @name, &put_in(&1["bag"][3264], 1))
    Process.sleep(4_000)
    assert FakeWorld.body(world, @name)["bag"][3264] == 1
    Task.Supervisor.terminate_child(Agents.Tasks, hunt.pid)
  end

  test "sells empty flasks, whatever their number", %{world: world} do
    FakeWorld.change(world, &%{&1 | creatures: [@merchant]})
    FakeWorld.change(world, @name, &%{&1 | "bag" => %{284 => 100, 268 => 4}, "cap" => 5})
    hunt = Task.Supervisor.async_nolink(Agents.Tasks, fn -> Hunt.run(@name, {118, 104, 7}, 30, []) end)
    until("the sale", 20_000, fn -> FakeWorld.did(world, "sell") != [] end)
    assert %{284 => 0, 268 => 4} = FakeWorld.body(world, @name)["bag"]
    Task.Supervisor.terminate_child(Agents.Tasks, hunt.pid)
  end

  test "without mana a mage takes a club, and the wand again when there is some", %{world: world} do
    poor = Map.merge(@druid, %{"mana" => 0, "gold" => 0, "bag" => %{3264 => 1}})
    FakeWorld.change(world, @name, &Map.merge(&1, poor))
    until("the rod", fn -> "snakebite rod" in Body.look_in_bags(@name)["worn"] end)
    Club.take_up(@name)
    me = Body.look_in_bags(@name)
    assert Club.held?(me) and Club.spent?(me)
    assert %{3282 => 0, 3066 => 1} = FakeWorld.body(world, @name)["bag"]
    # Not twice.
    Club.take_up(@name)
    assert [_] = FakeWorld.did(world, "provide")

    # The rod is not for sale meanwhile, but other things are.
    FakeWorld.change(world, &%{&1 | creatures: [@merchant]})
    until("the merchant", fn -> Body.see(@name)["creatures"] != [] end)
    Hunt.sell_loot(@name, [], 250)
    assert %{3264 => 0, 3066 => 1} = FakeWorld.body(world, @name)["bag"]

    assert Club.held?(Club.put_away(@name, me))
    FakeWorld.change(world, @name, &%{&1 | "mana" => &1["maxMana"]})
    until("the mana", fn -> Body.see(@name)["mana"] > 100 end)
    me = Club.put_away(@name, Body.look_in_bags(@name))
    refute Club.held?(me) or Club.spent?(me)
    assert %{"worn" => %{"left_hand" => "Snakebite Rod"}, "bag" => %{3282 => 0}} = FakeWorld.body(world, @name)
  end

  test "without mana a mage throws loot away for the club, but only when there is no free slot", %{world: world} do
    full = %{266 => 20, 999 => 1, 3457 => 1}
    drained = Map.merge(@druid, %{"mana" => 0, "bag" => full, "slots" => 3})
    FakeWorld.change(world, @name, &Map.merge(&1, drained))
    until("the full bag", fn -> Tidy.full?(Body.look_in_bags(@name)) and Body.see(@name)["vocation"] == "Druid" end)
    Club.take_up(@name)
    assert Club.held?(Body.look_in_bags(@name))
    # What is no loot stays: the potions and the shovel.
    assert %{266 => 20, 999 => 0, 3457 => 1, 3066 => 1} = FakeWorld.body(world, @name)["bag"]
  end

  test "a hunt with a wand ends when there is neither mana nor money", %{world: world} do
    spent = %{"worn" => %{"left_hand" => "Snakebite Rod"}, "mana" => 0, "gold" => 0, "bank" => 0}
    FakeWorld.change(world, @name, &Map.merge(&1, spent))
    until("the rod", fn -> "snakebite rod" in Body.look_in_bags(@name)["worn"] end)
    assert Hunt.run(@name, {118, 104, 7}, 30, []) == {:over, "out of mana"}
  end

  @tag creatures: [FakeWorld.wasp(1, {130, 128})]
  test "a hunt that gets no further at one place twice does not try a third time", %{world: world} do
    # The merchant and the hunting ground are both behind the wasp, which nothing hurts.
    druid = Map.merge(@druid, %{"level" => 13, "pos" => %{"x" => 133, "y" => 128, "z" => 7}, "cap" => 5})
    FakeWorld.change(world, @name, &Map.merge(&1, Map.put(druid, "bag", %{3264 => 3})))
    until("the rod", fn -> match?(%{"worn" => [_, _], "level" => 13}, Body.look_in_bags(@name)) end)
    hunt = Task.Supervisor.async_nolink(Agents.Tasks, fn -> Hunt.run(@name, {118, 104, 7}, 30, []) end)
    assert {:stuck, _} = catch_exit(Task.await(hunt, 60_000))
  end

  test "sells what earlier hunts left in the bag, and goes on", %{world: world} do
    FakeWorld.change(world, &%{&1 | creatures: [@merchant]})
    FakeWorld.change(world, @name, &%{&1 | "bag" => %{3264 => 3, 268 => 4}, "cap" => 5})
    hunt = Task.Supervisor.async_nolink(Agents.Tasks, fn -> Hunt.run(@name, {118, 104, 7}, 30, []) end)
    until("the sale", 20_000, fn -> FakeWorld.did(world, "sell") != [] end)
    FakeWorld.change(world, @name, &%{&1 | "cap" => 300})
    until("the hunting ground", 30_000, fn -> elem(at(world), 0) >= 115 end)
    assert Process.alive?(hunt.pid)
    # Potions are no loot.
    assert %{3264 => 0, 268 => 4} = FakeWorld.body(world, @name)["bag"]
    Task.Supervisor.terminate_child(Agents.Tasks, hunt.pid)
  end

  test "throws away what nobody buys when it is too heavy to hunt with, and nothing else", %{world: world} do
    FakeWorld.change(world, &%{&1 | creatures: [@merchant]})
    FakeWorld.change(world, @name, &%{&1 | "bag" => %{999 => 2, 268 => 4}, "cap" => 5})
    hunt = Task.Supervisor.async_nolink(Agents.Tasks, fn -> Hunt.run(@name, {118, 104, 7}, 30, []) end)
    until("the weight off", 40_000, fn -> FakeWorld.body(world, @name)["bag"][999] == 0 end)
    until("the hunting ground", 40_000, fn -> elem(at(world), 0) >= 115 end)
    assert Process.alive?(hunt.pid)
    assert %{268 => 4} = FakeWorld.body(world, @name)["bag"]
    Task.Supervisor.terminate_child(Agents.Tasks, hunt.pid)
  end

  @archer %{"left_hand" => "Bow", "right_hand" => "Blue Quiver"}
  defp archer(world, more), do: FakeWorld.change(world, @name, &Map.merge(&1, Map.put(more, "worn", @archer)))

  defp arrows(world),
    do: with(%{"quiver" => loaded, "bag" => bag} <- FakeWorld.body(world, @name), do: {loaded, bag[3447]})

  @tag creatures: [FakeWorld.rat(1, {130, 128})]
  test "loads the quiver on the way, when a monster stands in it", %{world: world} do
    archer(world, %{"quiver" => 0, "bag" => %{3447 => 30}})
    FakeWorld.change(world, @name, &%{&1 | "pos" => %{"x" => 127, "y" => 128, "z" => 7}})
    until("the bow", fn -> Body.look_in_bags(@name)["quiver"] == 0 end)
    assert Walk.to(@name, {133, 128, 7}) == :ok
    assert {loaded, 0} = arrows(world)
    assert loaded > 0
  end

  test "loads the quiver before the way there, and again when it is empty", %{world: world} do
    archer(world, %{"bag" => %{3447 => 150}})
    hunt = Task.Supervisor.async_nolink(Agents.Tasks, fn -> Hunt.run(@name, {118, 104, 7}, 30, []) end)
    until("the first step", fn -> FakeWorld.did(world, "walk") != [] end)
    assert arrows(world) == {100, 50}
    FakeWorld.change(world, @name, &%{&1 | "quiver" => 0})
    until("the rest", 25_000, fn -> arrows(world) == {50, 0} end)
    Task.Supervisor.terminate_child(Agents.Tasks, hunt.pid)
  end

  test "a paladin keeps a few spears, and nobody else does", %{world: world} do
    archer(world, %{"vocation" => "Paladin", "bag" => %{3277 => 27}})
    until("the spears", fn -> Acts.count(Body.look_in_bags(@name), 3277) == 27 end)
    assert Acts.count(Tidy.tidy(@name), 3277) == 8
    assert Spear.kept(Body.see(@name)) == ["spear"] and Spear.kept(%{"vocation" => "Knight"}) == []
    refute Tidy.untidy?(Body.see(@name))
  end

  test "without arrows a paladin throws the spears it has, until there are arrows again", %{world: world} do
    archer(world, %{"vocation" => "Paladin", "bag" => %{3277 => 9, 268 => 4}})
    until("the bow", fn -> Body.look_in_bags(@name)["quiver"] == 0 end)
    me = Spear.take_up(@name, Spear.put_away(@name, Body.see(@name)))
    assert "spear" in me["worn"] and Spear.bows(me) == ["bow"] and Spear.ammunition(me) == "arrow"
    assert Spear.put_away(@name, me) == me
    FakeWorld.change(world, @name, &put_in(&1["bag"][3447], 20))
    until("the arrows", fn -> Acts.count(Body.look_in_bags(@name), "arrow") == 20 end)
    me = Spear.take_up(@name, Spear.put_away(@name, Body.see(@name)))
    assert "bow" in me["worn"] and not Spear.held?(me)
  end

  test "with nothing to shoot the reflexes cast, and the hunt does not cast on top of it", %{world: world} do
    archer(world, %{"vocation" => "Paladin", "level" => 40, "gold" => 0, "mana" => 1_000, "maxMana" => 1_000})
    until("the bow", fn -> match?(%{"level" => 40, "worn" => [_, _ | _]}, Body.look_in_bags(@name)) end)
    Body.reflexes(@name, %{strike: true})
    me = Body.see(@name)
    foe = %{"id" => 1, "name" => "Rat", "x" => me["pos"]["x"] + 1, "y" => me["pos"]["y"], "z" => 7}
    long_ago = Agents.Clock.now() - 60_000
    assert Hunt.cast(@name, me, foe, ["exori ico"], long_ago) == long_ago
    assert FakeWorld.said(world) == []
    # With arrows it is for the hunt to cast.
    FakeWorld.change(world, @name, &%{&1 | "bag" => %{3447 => 5}})
    until("the arrows", fn -> Acts.count(Body.look_in_bags(@name), "arrow") == 5 end)
    assert Hunt.cast(@name, Body.see(@name), foe, ["exori ico"], long_ago) > long_ago
    assert [%{"text" => "exori ico"}] = FakeWorld.said(world)
  end

  test "goes to town with the last arrows, and shoots them when there is no money for more", %{world: world} do
    FakeWorld.change(world, &%{&1 | creatures: [@merchant]})
    archer(world, %{"quiver" => 25, "bag" => %{3577 => 5}, "gold" => 0})
    hunt = Task.Supervisor.async_nolink(Agents.Tasks, fn -> Hunt.run(@name, {118, 104, 7}, 30, []) end)
    until("the hunting ground", 20_000, fn -> elem(at(world), 0) >= 115 end)
    # No money: it stays with what it has.
    Process.sleep(1_000)
    assert Process.alive?(hunt.pid) and FakeWorld.did(world, "buy") == []
    FakeWorld.change(world, @name, &%{&1 | "quiver" => 0})
    until("no more", 20_000, fn -> not Process.alive?(hunt.pid) end)
    assert {:over, "out of supplies"} = Task.await(hunt)

    FakeWorld.change(world, @name, &%{&1 | "quiver" => 25, "gold" => 50_000})
    hunt = Task.Supervisor.async_nolink(Agents.Tasks, fn -> Hunt.run(@name, {118, 104, 7}, 30, []) end)
    until("new arrows", 30_000, fn -> elem(arrows(world), 1) == 175 end)
    Task.Supervisor.terminate_child(Agents.Tasks, hunt.pid)
  end

  test "suggests what suits a character and can be reached" do
    me = Map.merge(Body.see(@name), %{"level" => 8})
    assert [%{monster: "Rat", exp: 15, at: {_, _, 7}}] = Guide.hunts(me, 4, 300)
    assert Guide.hunts(me, 4, 5) == []
    # The only monsters around are rats, and this one hurts them; see Agents.Arms for the others.
    assert [_] = Guide.hunts(%{me | "worn" => ["snakebite rod"]}, 4, 300)
    assert Guide.hunts(%{me | "level" => 200}, 4, 300) == []
    assert length(Guide.tour({118, 104, 7}, 18)) == 3
  end

  test "two long searches at a time, and a dead one makes room" do
    test = self()

    search = fn name ->
      spawn(fn ->
        GenServer.call(Guide, :take, :infinity)
        send(test, name)
        Process.sleep(:infinity)
      end)
    end

    first = search.(:first)
    assert_receive :first
    search.(:second)
    assert_receive :second
    search.(:third)
    refute_receive :third, 200
    # The short ones do not wait.
    assert %{steps: 5} = Guide.route({100, 100, 7}, {105, 100, 7})
    Process.exit(first, :kill)
    assert_receive :third
  end
end
