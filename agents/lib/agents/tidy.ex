defmodule Agents.Tidy do
  @moduledoc """
  Makes room in the bag of a synthetic player. Every monster of this world drops christmas
  tokens, which nobody buys: within an hour they take every slot, and a full bag keeps out
  the gold of the dead as well as new potions. Meat weighs as much as armour: sixty pieces
  are all that a young druid can carry. So do the spears a paladin keeps for want of arrows.
  """
  alias Agents.{Acts, Body, Spot}

  # By number: other tokens are worth something.
  @token 6526
  @flasks [283, 284, 285]
  @gold 3031
  @stack 100
  # With more than the first number of these it throws down all but the second.
  @meat {[3577, 3582], 30, 15}
  @spears {[3277], 16, 8}

  @doc "Whether there is something to throw away or to change, and enough of it, or no free slot."
  def untidy?(me) do
    tokens = Acts.count(me, @token)

    tokens >= @stack or surplus(me) != [] or (full?(me) and (tokens > 0 or full_stacks(me) != [])) or
      (closed?(me) and flasks(me) != [])
  end

  @doc "Whether the bag has no free slot."
  def full?(me), do: for(%{free: free, name: name} <- me["carried"], not (name =~ "quiver"), do: free) == [0]

  @doc "Whether not even gold finds a place: no free slot, and no stack of it that can grow."
  def closed?(me), do: full?(me) and not Enum.any?(me["carried"], &(&1.id == @gold and &1.count < @stack))

  @doc """
  Throws the tokens down where the character stands and changes full stacks of gold for
  platinum. Empty flasks can be sold: the smallest stack goes only if there is no other
  place for gold.
  """
  def tidy(name) do
    me = Body.look_in_bags(name)
    tokens = Enum.filter(me["carried"], &(&1.id == @token))
    gold = full_stacks(me)
    surplus = surplus(me)
    drop(name, tokens ++ surplus)
    Enum.all?(gold, fn _ -> done?(name, "useOn", %{item: %{id: @gold}, target: %{self: true}}) end)
    me = if tokens != [] or gold != [] or surplus != [], do: Body.look_in_bags(name), else: me
    if closed?(me) and flasks(me) != [], do: throw_away(name, [Enum.min_by(flasks(me), & &1.count)]), else: me
  end

  @doc "Throws down these of the things it carries, and looks at what is left."
  def throw_away(name, items) do
    drop(name, items)
    Body.look_in_bags(name)
  end

  @doc "The empty flasks it carries."
  def flasks(me), do: Enum.filter(me["carried"], &(&1.id in @flasks))

  defp surplus(me) do
    kept = if me["vocation"] =~ ~r/paladin/i, do: [@meat, @spears], else: [@meat]
    Enum.flat_map(kept, &surplus(me, &1))
  end

  # The last ones it finds are kept.
  defp surplus(me, {ids, most, enough}) do
    stacks = Enum.filter(me["carried"], &(&1.id in ids))
    all = Enum.sum_by(stacks, & &1.count)

    {surplus, _} =
      Enum.flat_map_reduce(stacks, if(all > most, do: all - enough, else: 0), fn stack, left ->
        count = min(stack.count, left)
        {if(count > 0, do: [%{stack | count: count}], else: []), left - count}
      end)

    surplus
  end

  # The world takes the first stack it finds, and only a full one can be changed.
  defp full_stacks(me),
    do: Enum.take_while(for(%{id: @gold} = coins <- me["carried"], do: coins), &(&1.count >= @stack))

  # A refusal, by a full tile for example, is the same for all of them.
  defp drop(name, items) do
    here = Spot.json(Spot.at(Body.see(name)["pos"]))
    Enum.all?(items, &done?(name, "move", %{item: %{id: &1.id}, to: here, count: &1.count}))
  end

  defp done?(name, op, args), do: match?({:ok, _}, Acts.act(name, op, args))
end
