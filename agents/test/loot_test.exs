defmodule Agents.LootTest do
  use ExUnit.Case, async: true
  alias Agents.Loot

  defp thing(item, count, buyers),
    do: %{
      item: item,
      count: count,
      buyers: for({npc, price, far} <- buyers, do: %{npc: npc, price: price, distance: far})
    }

  test "sells to whoever pays the most, not to whoever takes the most kinds" do
    things = [
      thing("lump of dirt", 3, [{"Tom", 2, 20}]),
      thing("bone", 2, [{"Tom", 1, 20}]),
      thing("sword", 2, [{"Sam", 25, 40}, {"Gamel", 20, 30}]),
      thing("old tome", 13, [{"Albinius", 30, 200}])
    ]

    assert Loot.near(things, 250) == [{"Albinius", ["old tome"]}, {"Sam", ["sword"]}]
    assert Loot.near(things, 100) == [{"Sam", ["sword"]}, {"Tom", ["lump of dirt", "bone"]}]
    assert Loot.near([thing("worm", 60, [])], 250) == []
  end

  test "crosses the sea only for enough of it" do
    honey = &thing("honeycomb", &1, [{"Fiona", 40, 942}])
    assert Loot.near([honey.(102)], 250) == []
    assert Loot.far([honey.(24)], 250) == nil
    assert Loot.far([honey.(25)], 250) == {"Fiona", ["honeycomb"]}
    assert Loot.far([honey.(20), thing("fang", 8, [{"Fiona", 35, 942}])], 250) == {"Fiona", ["honeycomb", "fang"]}
    # Close by is not far.
    assert Loot.far([thing("tome", 90, [{"Albinius", 30, 151}])], 250) == nil
  end
end
