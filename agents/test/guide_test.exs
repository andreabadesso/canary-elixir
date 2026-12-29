defmodule Agents.GuideTest do
  use ExUnit.Case
  alias Agents.Guide

  # Behind the wall live wasps, and brutes beside the only door to them. More rats, whom
  # brutes keep company.
  @door for(y <- 126..128, do: {"Brute", {134, y, 7}})
  @behind for(x <- 144..146, do: {"Wasp", {x, 95, 7}})

  @me %{
    "pos" => %{"x" => 100, "y" => 100, "z" => 7},
    "level" => 10,
    "maxHp" => 250,
    "gold" => 0,
    "bank" => 0,
    "carried" => [],
    "closed" => [],
    "worn" => []
  }

  defp hunts(spawns, me \\ @me) do
    FakeAtlas.share(spawns: spawns)
    start_supervised!({Guide, []})
    for hunt <- Guide.hunts(me, 6, 300), do: hunt.monster
  end

  test "the worst that come at once make the danger" do
    hunts([])
    assert Guide.danger(%{}) == 0
    # Half of the worst blow every two seconds, and three of them at a time.
    assert Guide.danger(%{"Rat" => 1}) == 2
    assert Guide.danger(%{"Rat" => 20}) == 6
    assert Guide.danger(%{"Rat" => 20, "Brute" => 1, "Deer" => 9}) == 25 + 2 + 2
  end

  test "hunts where it can bear whoever lives there" do
    assert "Wasp" in hunts(@behind)
  end

  test "stays away from what lives beside its prey, however little that is worth" do
    # Three brutes do 75 in a second: nobody with 250 health stands that for nine seconds.
    beside = for x <- 144..146, do: {"Brute", {x, 97, 7}}
    assert hunts(@behind ++ beside) == ["Rat"]
    stop_supervised!(Guide)
    assert "Wasp" in hunts(@behind ++ beside, %{@me | "maxHp" => 700})
  end

  test "stays away from what lives beside the way, too" do
    assert hunts(@behind ++ @door) == ["Rat"]
    stop_supervised!(Guide)
    assert "Wasp" in hunts(@behind ++ @door, %{@me | "maxHp" => 700})
  end

  test "whoever stands in the middle of danger still gets a place that he can bear" do
    # Brutes all around: every way leads past them.
    around = for x <- 99..101, do: {"Brute", {x, 100, 7}}
    assert "Rat" in hunts(around)
  end

  test "with nothing but danger around, the least of it" do
    # Too weak for the rats, even.
    assert hunts(@behind, %{@me | "maxHp" => 40}) |> length() == 1
  end
end
