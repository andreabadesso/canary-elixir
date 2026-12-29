defmodule Agents.DeadlyTest do
  use ExUnit.Case, async: true
  alias Agents.{Deadly, Life}

  defp hunt(x, z \\ 7, exp \\ 0), do: %{at: {x, 0, z}, exp: exp}

  test "one hunting ground for each character, by rule" do
    assert Deadly.choose([:a, :b, :c], [], 4) == :b
    assert Deadly.choose([], [], 4) == nil
  end

  test "nobody goes back to the place that killed them, until nothing else is left" do
    [fort, cave, field] = [hunt(0), hunt(100), hunt(200)]
    # Of the same fort.
    cellar = hunt(45, 10)
    assert Deadly.wanted([]) == 4

    once = Deadly.add([], fort.at, 0)
    assert Deadly.safe([cellar, cave], once) == {[cave], once}

    twice = Deadly.add(once, cave.at, 1)
    assert Deadly.wanted(twice) == 6
    assert Deadly.safe([fort, hunt(30), cave, field], twice) == {[field], twice}
    assert Deadly.safe([], twice) == {[], twice}
    # The one that killed longest ago gets another chance.
    assert Deadly.safe([fort, cave], twice) == {[fort], tl(twice)}

    assert Deadly.recent(twice, 6 * 3_600_000) == tl(twice)
    assert Deadly.recent(twice, 24 * 3_600_000) == []
    assert Deadly.wanted(List.duplicate(hd(twice), 20)) == 12
  end

  test "whoever died twice needs weaker monsters" do
    hunts = [hunt(0, 7, 90), hunt(100, 7, 20), hunt(200, 7, 50)]
    [one | _] = two = [] |> Deadly.add({900, 0, 7}, 0) |> Deadly.add({900, 0, 7}, 0)
    assert Deadly.choose(hunts, [one], 0).exp == 90
    assert Deadly.choose(hunts, two, 0).exp == 20
  end

  test "hunts that come to nothing are tried again later and later" do
    assert Enum.map([0, 1, 2, 3], &Life.rest_after/1) == [0, 45_000, 90_000, 180_000]
    assert Life.rest_after(20) == 600_000 and Life.rest_after(100_000) == 600_000
  end
end
