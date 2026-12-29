defmodule Agents.GearTest do
  use ExUnit.Case
  alias Agents.Gear

  setup_all do: FakeAtlas.share()

  @me %{
    "pos" => %{"x" => 100, "y" => 100, "z" => 7},
    "level" => 60,
    "cap" => 400,
    "gold" => 600,
    "bank" => 1_000,
    "worn" => ["brass helmet"],
    "carried" => []
  }
  defp better(me), do: Gear.better(Map.merge(@me, me), head())
  defp head, do: "Elite Knight" |> Gear.places() |> List.keyfind("head", 0) |> elem(1)

  test "buys the best that it can pay for, and keeps enough for potions" do
    assert %{item: "steel helmet", npc: "Xodet", price: 580} = better(%{})
    assert %{item: "soldier helmet"} = better(%{"gold" => 579})
    assert better(%{"gold" => 119}) == nil
  end

  test "leaves alone what is better, or not on the ladder, and buys nothing too heavy to carry" do
    assert better(%{"worn" => ["steel helmet"]}) == nil
    assert better(%{"worn" => ["royal helmet"]}) == nil
    assert better(%{"worn" => []}) == nil
    assert better(%{"cap" => 100}) == nil
    # Nobody near enough sells it.
    assert better(%{"pos" => %{"x" => 1_000, "y" => 100, "z" => 7}}) == nil
  end

  test "wears what it found, and does not buy what is in the bag" do
    found = fn item -> [%{id: 3351, name: item, count: 1}] end
    assert Gear.found(Map.put(@me, "carried", found.("steel helmet")), head()) == "steel helmet"
    assert Gear.found(Map.put(@me, "carried", found.("leather helmet")), head()) == nil
    assert Gear.found(@me, head()) == nil
    assert better(%{"carried" => found.("steel helmet")}) == nil
  end

  test "says whether it is worth a way through town" do
    knight = Map.put(@me, "vocation", "Elite Knight")
    assert Gear.affordable?(knight)
    refute Gear.affordable?(%{knight | "gold" => 0})
    refute Gear.affordable?(%{knight | "worn" => ["steel helmet"]})
    # What it bought and could not put on is not tried again during this hunt.
    Process.put({Gear, "head"}, :refused)
    refute Gear.affordable?(knight)
  end

  test "knows who wears what" do
    assert [{"left_hand", [{"snakebite rod", 6} | _]}] = Gear.places("Elder Druid")
    assert [{"left_hand", [{"wand of vortex", 6} | _]}] = Gear.places("Master Sorcerer")
    assert ["armor", "head", "legs"] = for({place, _} <- Gear.places("Royal Paladin"), do: place)
    assert Gear.places("Exalted Monk") == []
  end
end
