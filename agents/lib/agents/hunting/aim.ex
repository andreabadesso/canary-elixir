defmodule Agents.Hunting.Aim do
  @moduledoc "Which blow brings the most from a tile, for what it costs in mana, runes and time."
  alias Agents.Hunting.{Arsenal, Ground}
  import Bitwise
  import Ground, only: [gap: 2]

  @doc """
  What a unit could use now against some foes: every blow it has the mana and the rune
  for, when it is ready, what each foe would lose to it, and the most it could be worth.
  This is the same from wherever it is thrown, and a caster weighs a hundred tiles many
  times a second. `wanted` is a kind of monster to hit first, in small letters.
  """
  def arms(params, unit, foes, ready, wanted) do
    %{thrift: thrift, coin: coin, hoard: hoard, finish: finish} = params
    skill = if unit.role in [:knight, :monk], do: unit.skill, else: unit.magic

    for blow <- Arsenal.blows(unit.role),
        unit.level >= blow.level,
        unit.mana >= blow.mana,
        blow.gold == 0 or Map.get(unit.bag, blow.name, 0) > 0,
        reduce: [] do
      arms ->
        {low, high} = Arsenal.power(blow.power, unit.level, skill, unit.attack)
        damage = (low + high) / 2

        gains =
          for foe <- foes do
            case foe.breed.weak[blow.element] do
              weak when weak > 0 ->
                dealt = damage * weak
                gain = if dealt >= foe.left, do: foe.left + finish, else: dealt
                {foe.id, if(wanted && String.contains?(foe.name, wanted), do: gain * 3, else: gain)}

              _ ->
                {foe.id, 0}
            end
          end

        price = {blow.mana * thrift, blow.gold * coin, (blow.cooldown - 2000) / 1000 * hoard}

        most =
          Enum.reduce(gains, 0, fn {_, gain}, most -> if blow.aim == :bolt, do: max(most, gain), else: most + gain end)

        top = worth(most, price)
        if top > 0, do: [{blow, Map.get(ready, blow.name, 0), price, gains, top} | arms], else: arms
    end
    |> Enum.reverse()
  end

  @doc "What an arm could be worth at most."
  def top(arm), do: elem(arm, 4)

  @doc """
  The best use of the next attack from a tile, against foes standing at `places`, if it
  is worth more than `floor`: `{value, blow, side, target}`, else `{floor, nil, _, _}`.
  `exact` also asks whether a spell gets there.
  """
  def best(ground, from, places, arms, time, floor, exact) do
    Enum.reduce(arms, {floor, nil, 0, nil}, fn {blow, ready, price, gains, top}, best ->
      cond do
        ready > time or top <= elem(best, 0) -> best
        blow.aim == :bolt -> bolt(places, gains, best, ground, from, blow, price)
        blow.aim == :throw -> throw_at(places, best, places, gains, ground, from, blow, price)
        exact -> sweep(0, tuple_size(blow.masks), best, places, gains, ground, from, blow, price)
        true -> turn(blow, price, best, swept(places, gains, blow.sides, from, 0, 0, 0, 0))
      end
    end)
  end

  defp bolt([at | places], [{id, gain} | gains], best, ground, from, blow, price) do
    value = if gain > 0 and gap(at, from) <= blow.range, do: worth(gain, price), else: 0
    best = if value > elem(best, 0) and Ground.clear?(ground, from, at), do: {value, blow, 0, %{on: id}}, else: best
    bolt(places, gains, best, ground, from, blow, price)
  end

  defp bolt([], [], best, _, _, _, _), do: best

  defp throw_at([center | centers], best, places, gains, ground, from, blow, price) do
    value =
      if gap(center, from) <= blow.range,
        do: worth(caught(places, gains, elem(blow.masks, 0), center, 0), price),
        else: 0

    best =
      if value > elem(best, 0) and Ground.clear?(ground, from, center), do: {value, blow, 0, %{at: center}}, else: best

    throw_at(centers, best, places, gains, ground, from, blow, price)
  end

  defp throw_at([], best, _, _, _, _, _, _), do: best

  defp sweep(sides, sides, best, _, _, _, _, _, _), do: best

  defp sweep(side, sides, best, places, gains, ground, from, blow, price) do
    sum = caught_in_view(places, gains, elem(blow.masks, side), from, ground, 0)
    sweep(side + 1, sides, better(best, sum, side, blow, price), places, gains, ground, from, blow, price)
  end

  # The same without asking for a view, which is what most tiles are weighed by: the foes
  # are gone through once for all sides.
  defp turn(%{masks: {_}} = blow, price, best, {north, _, _, _}), do: better(best, north, 0, blow, price)

  defp turn(blow, price, best, {north, east, south, west}) do
    best
    |> better(north, 0, blow, price)
    |> better(east, 1, blow, price)
    |> better(south, 2, blow, price)
    |> better(west, 3, blow, price)
  end

  defp better(best, sum, side, blow, price) do
    value = worth(sum, price)
    if value > elem(best, 0), do: {value, blow, side, %{}}, else: best
  end

  defp swept([{x, y} | places], [{_, gain} | gains], sides, {fx, fy} = from, n, e, s, w) do
    case Arsenal.sides(sides, x - fx, y - fy) do
      0 ->
        swept(places, gains, sides, from, n, e, s, w)

      hit ->
        n = if (hit &&& 1) != 0, do: n + gain, else: n
        e = if (hit &&& 2) != 0, do: e + gain, else: e
        s = if (hit &&& 4) != 0, do: s + gain, else: s
        w = if (hit &&& 8) != 0, do: w + gain, else: w
        swept(places, gains, sides, from, n, e, s, w)
    end
  end

  defp swept([], [], _, _, n, e, s, w), do: {n, e, s, w}

  defp caught([{x, y} | places], [{_, gain} | gains], mask, {fx, fy} = from, sum),
    do: caught(places, gains, mask, from, if(Arsenal.covers?(mask, x - fx, y - fy), do: sum + gain, else: sum))

  defp caught([], [], _, _, sum), do: sum

  defp caught_in_view([{x, y} = at | places], [{_, gain} | gains], mask, {fx, fy} = from, ground, sum) do
    hit = Arsenal.covers?(mask, x - fx, y - fy) and Ground.clear?(ground, from, at)
    caught_in_view(places, gains, mask, from, ground, if(hit, do: sum + gain, else: sum))
  end

  defp caught_in_view([], [], _, _, _, sum), do: sum

  defp worth(sum, {mana, gold, time}), do: sum - mana - gold - time
end
