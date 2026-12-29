defmodule Agents.WayTest do
  use ExUnit.Case
  alias Agents.{Guide, Spot, Way}

  setup_all do: FakeAtlas.share()

  setup do
    start_supervised!({Guide, []})
    :ok
  end

  @me %{"gold" => 0, "bank" => 0, "carried" => [%{id: 3003, name: "rope", count: 1}], "closed" => []}
  @from {100, 100, 7}
  @to {120, 100, 7}

  defp onto(way, from, others \\ [], reach \\ 0), do: Way.onto(way, @me, from, MapSet.new(others), reach)
  defp places(way), do: Enum.flat_map(way.legs, &Way.places/1) |> Enum.dedup()

  # Every step leads to the tile beside it, or through a link.
  defp whole?(way, from) do
    ends = for leg <- way.legs, do: if(leg.link, do: leg.link.to, else: List.last(Way.places(leg)))

    [hd(way.legs).from | ends] |> Enum.zip(for(leg <- way.legs, do: leg.from)) |> Enum.all?(fn {a, b} -> a == b end) and
      hd(way.legs).from == from and List.last(ends) == way.goal
  end

  test "goes on from where it stopped, without a search" do
    way = Way.plan(@me, @from, @to, 0)
    assert onto(way, @from) == way
    assert Way.left(way) == 200

    rest = onto(way, {108, 100, 7})
    assert whole?(rest, {108, 100, 7})
    assert Way.left(rest) == 120
    assert places(rest) == Enum.drop(places(way), 8)
    # From beside it, by the short way back.
    back = onto(way, {108, 103, 7})
    assert whole?(back, {108, 103, 7})
    assert Way.left(back) in 140..160
    # And not at all from far away or from another floor.
    assert onto(way, {108, 120, 7}) == nil
    assert onto(way, {108, 94, 6}) == nil
  end

  test "goes around whoever stands on it, until right behind the last of them" do
    way = Way.plan(@me, @from, @to, 0)
    assert onto(way, @from, [{1, 1, 7}]) == way
    assert onto(way, @from, [@to]) == way

    people = [{105, 100, 7}, {110, 100, 7}]
    around = onto(way, @from, people)
    assert whole?(around, @from)
    assert Enum.all?(people, &(&1 not in places(around)))
    assert {111, 100, 7} in places(around)
    # Whoever is behind already bothers nobody.
    assert onto(way, {111, 100, 7}, people) == onto(way, {111, 100, 7})

    # On the last tile: another one within reach of the goal.
    near = Way.plan(@me, @from, @to, 2)
    other = onto(near, @from, [List.last(places(near))], 2)
    assert List.last(places(other)) != List.last(places(near))
    assert Spot.distance(List.last(places(other)), @to) <= 2
  end

  test "goes straight on where there is no way around" do
    way = Way.plan(@me, {127, 128, 7}, {133, 128, 7}, 0)
    assert onto(way, {127, 128, 7}, [{130, 128, 7}]) == way
    # From beside it only the whole search helps.
    assert onto(%{way | goal: {133, 128, 7}}, {127, 127, 7}, [{130, 128, 7}]) == nil
  end

  test "holds until something about it changes" do
    way = Way.plan(@me, {103, 92, 6}, {108, 92, 6}, 0)
    grate = {105, 92, 6}
    assert hd(way.legs).link.at == grate
    assert Way.holds?(way, @me, {108, 92, 6})
    refute Way.holds?(nil, @me, {108, 92, 6}) or Way.holds?(%{way | legs: []}, @me, {108, 92, 6})
    refute Way.holds?(way, @me, {109, 92, 6})
    refute Way.holds?(way, %{@me | "carried" => []}, {108, 92, 6})
    refute Way.holds?(way, %{@me | "closed" => [grate]}, {108, 92, 6})
    # What closed behind it, or elsewhere, does not matter.
    assert Way.holds?(%{way | legs: tl(way.legs)}, %{@me | "closed" => [grate]}, {108, 92, 6})

    boat = %Atlas.Link{kind: :npc, at: {1, 1, 7}, to: {2, 2, 7}, cost: 100}
    sail = %{way | legs: [%{directions: [], from: {1, 1, 7}, to: {2, 2, 7}, door: nil, link: boat} | way.legs]}
    refute Way.holds?(sail, %{@me | "bank" => 99}, {108, 92, 6})
    assert Way.holds?(sail, %{@me | "bank" => 60, "gold" => 40}, {108, 92, 6})
  end

  test "keeps the passages on it" do
    way = Way.plan(@me, {101, 92, 6}, {109, 92, 6}, 0)
    rest = onto(way, {103, 92, 6})
    assert whole?(rest, {103, 92, 6})
    assert [%{link: %{at: {105, 92, 6}}} | _] = rest.legs
    # Somebody right before the grate: it can be used from the other side, too.
    around = onto(way, {103, 92, 6}, [{104, 92, 6}])
    assert whole?(around, {103, 92, 6})
    refute {104, 92, 6} in places(around)
    assert Enum.any?(around.legs, &match?(%{link: %{at: {105, 92, 6}}}, &1))
  end
end
