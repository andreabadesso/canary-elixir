defmodule Agents.OutfitTest do
  use ExUnit.Case
  alias Agents.{Cast, Outfit}

  defp counts(bag), do: Map.new(bag, &{&1.id, &1.count})

  # The numbers are those of gateway/src/hunt/roster.ts.
  test "wears what suits the vocation and the level" do
    assert Outfit.gear(:druid, 21) ==
             %{head: 3574, armor: 3567, legs: 645, feet: 3552, left: 3069, right: 3059, backpack: 2854}

    assert Outfit.gear(:knight, 59) ==
             %{head: 3385, armor: 3381, legs: 3371, feet: 3079, left: 14040, right: 3436, backpack: 2854}

    assert %{left: 3350, right: 35562} = Outfit.gear(:paladin, 7)
    # Fists need both hands.
    assert %{left: 50271} = monk = Outfit.gear(:monk, 45)
    refute is_map_key(monk, :right)
  end

  test "knows who has nothing left and no money for more" do
    FakeAtlas.share()
    things = [%{id: 266, name: "health potion", count: 5}]
    me = %{"level" => 59, "vocation" => "Knight", "hp" => 100, "maxHp" => 100, "mana" => 0, "maxMana" => 100}
    me = Map.merge(me, %{"gold" => 7, "bank" => 0, "worn" => ["steel axe"], "carried" => things})

    refute Outfit.destitute?(me)
    assert Outfit.destitute?(%{me | "carried" => []})
    refute Outfit.destitute?(%{me | "carried" => [], "bank" => 1_000})
    # Hurt with nothing to eat, a wand without mana, a bow without arrows.
    assert Outfit.destitute?(%{me | "hp" => 47})
    refute Outfit.destitute?(%{me | "hp" => 47, "carried" => [%{id: 3577, name: "meat", count: 1} | things]})
    assert Outfit.destitute?(%{me | "worn" => ["wand of cosmic energy"]})
    refute Outfit.destitute?(%{me | "worn" => ["wand of cosmic energy"], "mana" => 50})
    assert Outfit.destitute?(%{me | "worn" => ["bow", "blue quiver"]})
  end

  test "carries tools, a few potions, food, and plain arrows in the quiver" do
    assert counts(Outfit.bag(:sorcerer, 23, [])) == %{3003 => 1, 3457 => 1, 266 => 20, 268 => 20, 3577 => 20}
    bag = Outfit.bag(:paladin, 60, [])
    assert %{id: 3447, count: 200, quiver: true} in bag
    assert %{236 => 20, 237 => 20} = counts(bag)
  end

  test "whoever has the light shovel needs no other" do
    assert %{3003 => 1} = tools = counts(Outfit.bag(:knight, 8, [%{id: 5710, name: "light shovel", count: 1}]))
    refute is_map_key(tools, 3457)
  end

  test "there is something for everybody at every level" do
    for %{vocation: vocation} <- Cast.all(), level <- [1, 100, 1_000] do
      assert map_size(Outfit.gear(vocation, level)) >= 6
      assert Enum.all?(Outfit.bag(vocation, level, []), &(&1.count > 0))
    end
  end
end
