defmodule Agents.Hunting.Breed do
  @moduledoc """
  What the brain knows about a kind of monster: `hp`, `exp`, `speed`, how much of each
  element gets through (`weak`), the damage per second next to it (`close`) and from afar
  (`far`), and how far that goes (`reach`).
  """

  @elements ~w(physical energy earth fire ice death holy)a

  @doc """
  From a monster of `Atlas.Lore` and its attacks, `%{every: ms, chance: per cent, low: _,
  high: _, reach: tiles}`.
  """
  def of(monster, attacks) do
    {close, far, reach} =
      Enum.reduce(attacks, {0, 0, 1}, fn attack, {close, far, reach} ->
        second = (attack.low + attack.high) / 2 * (attack.chance / 100) / (attack.every / 1000)
        if attack.reach <= 1, do: {close + second, far, reach}, else: {close, far + second, max(reach, attack.reach)}
      end)

    weak = Map.new(@elements, &{&1, max(0, 1 - Map.get(monster.elements, Atom.to_string(&1), 0) / 100)})
    %{hp: monster.hp, exp: monster.exp, speed: monster.speed, weak: weak, close: close, far: far, reach: reach}
  end
end
