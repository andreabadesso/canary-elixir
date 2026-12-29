defmodule Agents.PacketTest do
  use ExUnit.Case, async: true
  alias Agents.Packet

  defp packet(more), do: Map.merge(%{"events" => [], "results" => [], "gone" => []}, more)

  test "packets that wait together become one, in order, with the latest states" do
    waiting =
      []
      |> Packet.add({1, packet(%{"events" => [1], "states" => ["old"], "results" => ["a"]})})
      |> Packet.add({2, packet(%{"events" => [2], "calls" => ["x"]})})
      |> Packet.add({3, packet(%{"events" => [3], "states" => ["new"], "results" => ["b"], "gone" => [7]})})

    assert waiting == [
             {3,
              %{"events" => [1, 2, 3], "states" => ["new"], "results" => ["a", "b"], "gone" => [7], "calls" => ["x"]}}
           ]
  end

  test "who left and came back does not leave last, and a restarted world stands apart" do
    left = {1, packet(%{"gone" => [7]})}
    assert [^left, {2, _}] = Packet.add([left], {2, packet(%{"states" => ["back"]})})
    assert [_, _] = Packet.add([{1, packet(%{"results" => ["a"]})}], {2, packet(%{"hello" => true})})
  end

  test "a packet nobody read goes back in front" do
    assert [{2, %{"events" => [1, 2]}}] =
             Packet.back([{2, packet(%{"events" => [2]})}], {1, packet(%{"events" => [1]})})
  end

  test "old news is dropped, but not who left" do
    packets = [
      {1, packet(%{"events" => [1], "results" => ["a"], "gone" => [7], "calls" => ["x"]})},
      {2, packet(%{"calls" => ["y"]})}
    ]

    assert {["x", "y"], [{1, %{"events" => [], "results" => [], "gone" => [7]} = first}, {2, _}]} =
             Packet.drop_news(packets)

    refute first["calls"]
  end
end
