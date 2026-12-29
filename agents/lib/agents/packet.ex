defmodule Agents.Packet do
  @moduledoc """
  Packets waiting for the gateway, as `{number, packet}`, oldest first. Those that
  wait together become one, as long as the gateway understands the same from it: it
  reads states, events, results, who is gone and calls, in this order.
  """

  @most_events 2_000
  @most_packets 50

  def add([], entry), do: [entry]

  def add(waiting, {number, packet} = entry) do
    {before, [{_, last}]} = Enum.split(waiting, -1)
    if one?(last, packet), do: before ++ [{number, join(last, packet)}], else: waiting ++ [entry]
  end

  @doc "Puts a packet that nobody read back in front."
  def back([], entry), do: [entry]

  def back([{number, next} | rest] = waiting, {_, packet} = entry) do
    if one?(packet, next), do: [{number, join(packet, next)} | rest], else: [entry | waiting]
  end

  def without_results(waiting), do: for({number, packet} <- waiting, do: {number, %{packet | "results" => []}})

  @doc "Nobody wants to hear old news later: only who is there and who left stays. Returns the calls, too."
  def drop_news(waiting) do
    {Enum.flat_map(waiting, fn {_, packet} -> packet["calls"] || [] end),
     for(
       {number, packet} <- waiting,
       do: {number, Map.merge(Map.delete(packet, "calls"), %{"events" => [], "results" => []})}
     )
     |> Enum.take(-@most_packets)}
  end

  # Somebody who left and came back must not leave after coming back, and a
  # restart of the world comes before everything that it brings.
  defp one?(earlier, later), do: !later["hello"] and (earlier["gone"] == [] or later["states"] == nil)

  # Only the latest states count: they are what a character sees now.
  defp join(earlier, later) do
    Map.merge(earlier, later, fn
      "events", a, b -> Enum.take(a ++ b, -@most_events)
      name, a, b when name in ["results", "gone", "calls"] -> a ++ b
      _, _, b -> b
    end)
  end
end
