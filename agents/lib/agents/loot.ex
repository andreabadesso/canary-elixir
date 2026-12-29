defmodule Agents.Loot do
  @moduledoc """
  To whom to sell: whoever pays most for all of it, not whoever takes the most kinds. Things
  are `%{item: name, count: n, buyers: [%{npc: _, price: _, distance: _}]}`.
  """

  # The two merchants that pay the most; the rest is not worth the walk.
  @merchants 2
  # A merchant across the sea pays for ten minutes on the way with this much, which is what
  # hours of hunting leave.
  @worth_a_journey 1_000

  @doc "The merchants less than `within` tiles away to go to, best first: `[{npc, items}]`."
  def near(things, within), do: best(things, &(&1 < within), @merchants)

  @doc "The one further away than that who is worth a journey, or nil."
  def far(things, within) do
    with [{npc, items}] <- best(things, &(&1 >= within), 1),
         true <- worth(things, npc) >= @worth_a_journey,
         do: {npc, items},
         else: (_ -> nil)
  end

  defp best(_, _, 0), do: []

  defp best(things, reach?, left) do
    merchants = for %{buyers: buyers} <- things, %{npc: npc, distance: far} <- buyers, reach?.(far), uniq: true, do: npc

    case Enum.max_by(merchants, &worth(things, &1), fn -> nil end) do
      nil ->
        []

      npc ->
        {sold, kept} = Enum.split_with(things, &(price(&1, npc) > 0))
        [{npc, Enum.map(sold, & &1.item)} | best(kept, reach?, left - 1)]
    end
  end

  defp worth(things, npc), do: Enum.sum_by(things, &(price(&1, npc) * &1.count))
  defp price(%{buyers: buyers}, npc), do: Enum.find_value(buyers, 0, &(&1.npc == npc && &1.price))
end
