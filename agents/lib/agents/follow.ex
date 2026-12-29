defmodule Agents.Follow do
  @moduledoc "Stays next to a player and fights the monsters around them, until it is stopped."
  alias Agents.{Acts, Body, Clock, Hunt, Link, Senses, Spot, Walk}

  @doc "Never returns."
  def run(name, player, spells), do: follow(name, player, spells, %{last: nil, missing: 0, cast: Clock.now() - 60_000})

  defp follow(name, player, spells, trail) do
    me = Body.see(name)

    trail =
      case find(me, player) do
        nil -> search(name, player, trail)
        friend -> beside(name, me, friend, spells, %{trail | last: Spot.at(friend), missing: 0})
      end

    follow(name, player, spells, trail)
  end

  defp find(me, player), do: Enum.find(me["creatures"], &(&1["kind"] == "player" and &1["name"] == player))

  # They took stairs or a corner: go where they were last seen, once.
  defp search(name, player, trail) do
    if trail.last && trail.missing == 0, do: Walk.to(name, trail.last)
    missing = trail.missing + 1
    if rem(missing, 5) == 0, do: ask_the_party(name, player)
    Process.sleep(1_000)
    %{trail | missing: missing}
  end

  # Party members can be found from anywhere.
  defp ask_the_party(name, player) do
    with {:ok, %{} = party} <- Link.order("party", %{action: "status"}, Body.see(name)["id"]) do
      leader = %{"name" => party["leader"], "pos" => party["leaderPos"]}
      friend = Enum.find([leader | party["members"] || []], &(&1["name"] == player and &1["pos"] != nil))
      if friend, do: Walk.to(name, Spot.at(friend["pos"]), reach: 4, until: &(find(&1, player) != nil))
    end
  end

  defp beside(name, me, friend, spells, trail) do
    {player, at} = {friend["name"], Spot.at(friend)}
    foe = Enum.find(Senses.enemies(me), &(Spot.distance(Spot.at(&1), at) <= 4))

    trail =
      cond do
        foe != nil ->
          Acts.turn_on(name, me, foe)
          %{trail | cast: Hunt.cast(name, me, foe, spells, trail.cast)}

        Spot.distance(Spot.at(me["pos"]), at) > 2 ->
          Walk.to(name, fn -> with %{} = them <- find(Body.see(name), player), do: Spot.at(them) end, reach: 1)
          trail

        true ->
          trail
      end

    Process.sleep(400)
    trail
  end
end
