defmodule Agents.Hunting.Stance do
  @moduledoc """
  Where a caster stands: every tile within a few steps is weighed, what it gives against
  what it costs.
  """
  alias Agents.Hunting.{Aim, Arsenal, Ground}
  import Ground, only: [gap: 2, index: 2, sign: 1]

  # Steps away that are looked at, at most.
  @depth 7
  # Seconds of exposure that a position is judged by.
  @horizon 2
  @far Ground.far()

  @doc "The way to the best tile a few steps away, empty to stay."
  def choose(brain, unit, foes, goal, {duty, hands}, %{now: now, fronts: fronts, taken: taken}) do
    %{ground: ground, params: params} = brain
    back = duty[:post] == :back
    pace = Arsenal.step_ms(if unit.hasted, do: unit.speed * Arsenal.haste(unit.role).factor + 40, else: unit.speed)
    start = index(ground, unit.at)
    field = goal && Ground.field(ground, goal)

    # Whoever is after somebody else stays there; without knowing, next to a fighter means
    # after the fighter.
    foes =
      for foe <- foes do
        held = if foe.prey == nil, do: Enum.any?(fronts, &(gap(&1.at, foe.at) <= 1)), else: foe.prey != unit.id
        Map.merge(foe, %{held: held, stride: Arsenal.step_ms(foe.breed.speed)})
      end

    view = %{
      ground: ground,
      foes: foes,
      pace: pace,
      now: now,
      field: field,
      from: if(field && start >= 0, do: Ground.at(field, start), else: 0),
      pull: if(brain.mood == :fight, do: 0.3, else: 0.8),
      gain: params.greed * if(brain.mood == :flee, do: 0.2, else: 1),
      fear: params.fear * if(back, do: 1.6, else: 1),
      range: params.range + if(back, do: 2, else: 0),
      spacing: params.spacing,
      room: params.room,
      stride: params.stride,
      # The strongest first, since only what the best one brings counts here.
      arms:
        if(brain.mood == :gather,
          do: [],
          else: params |> Aim.arms(unit, foes, hands.ready, duty[:target]) |> Enum.sort_by(&Aim.top/1, :desc)
        ),
      free_at: hands.attack
    }

    here = {unit.at, 0, 0, []}
    best = {rate(view, here, nil) + params.settle, []}
    depth = min(@depth, ceil(2600 / pace))
    # Whoever dances may step back onto their own tile, which counts as taken.
    look_around([here], [], MapSet.put(taken, start), best, view, depth)
  end

  # Ring by ring: `tiles` are looked at in order, `found` are the ones behind them, last
  # first. A tile is `{at, steps, hurt, way}`.
  defp look_around([], [], _, {_, way}, _, _), do: Enum.reverse(way)

  defp look_around([], found, seen, best, view, depth),
    do: look_around(Enum.reverse(found), [], seen, best, view, depth)

  defp look_around([{_, steps, _, way} = tile | tiles], found, seen, {score, _} = best, view, depth) do
    value = if steps > 0, do: rate(view, tile, score), else: score
    best = if value > score, do: {value, way}, else: best
    {found, seen} = if steps < depth, do: step_out(tile, found, seen, view), else: {found, seen}
    look_around(tiles, found, seen, best, view, depth)
  end

  defp step_out({{x, y}, steps, hurt, way}, found, seen, view) do
    Enum.reduce(Arsenal.sides(), {found, seen}, fn {dx, dy}, {found, seen} = state ->
      at = {x + dx, y + dy}
      index = index(view.ground, at)

      if index < 0 or :binary.at(view.ground.walkable, index) == 0 or MapSet.member?(seen, index) do
        state
      else
        {[{at, steps + 1, hurt + brush(view.foes, at, view.pace, 0), [at | way]} | found], MapSet.put(seen, index)}
      end
    end)
  end

  # What it costs to walk past the foes that are free to hit.
  defp brush([], _, _, sum), do: sum

  defp brush([%{held: false} = foe | foes], at, pace, sum),
    do: brush(foes, at, pace, if(gap(foe.at, at) <= 1, do: sum + foe.breed.close * pace / 1000, else: sum))

  defp brush([_ | foes], at, pace, sum), do: brush(foes, at, pace, sum)

  # What a tile is worth. Most cannot beat `score` whatever is thrown from them, so what
  # they cost comes first, and then how much a blow would have to bring.
  defp rate(view, {{x, y} = at, steps, hurt, _}, score) do
    time = steps * view.pace
    places = Enum.map(view.foes, &if(&1.held, do: &1.at, else: approach(&1.at, at, div(time, &1.stride))))
    {exposure, nearest} = exposure(view.foes, places, at, hurt, 99)

    crowded =
      cond do
        nearest < view.range -> view.range - nearest
        nearest < 90 -> (nearest - view.range) * 0.3
        true -> 0
      end

    ways = Ground.ways(view.ground, x, y)
    narrow = if ways < 2, do: 3, else: if(ways < 3, do: 1, else: 0)
    pull = pull_of(view, at)

    worth = fn value ->
      view.gain * value / 100 - view.fear * exposure / 50 - view.spacing * crowded - narrow * view.room -
        view.stride * steps - pull
    end

    # A little less than needed, so that rounding never hides a better tile.
    floor = if score, do: max(0, (score - worth.(0)) * 100 / view.gain - 1.0e-6), else: 0

    view.ground
    |> Aim.best(at, places, view.arms, max(view.now + time, view.free_at), floor, false)
    |> elem(0)
    |> worth.()
  end

  defp pull_of(%{field: nil}, _), do: 0

  defp pull_of(%{field: field, from: from, pull: pull, ground: ground}, at) do
    case Ground.at(field, index(ground, at)) do
      @far -> 20 * pull
      steps -> (steps - from) * pull
    end
  end

  defp exposure([foe | foes], [place | places], at, exposure, nearest) do
    %{held: held, breed: breed} = foe
    far = gap(place, at)
    nearest = if held, do: nearest, else: min(nearest, far)
    exposure = if far <= 1 and not held, do: exposure + breed.close * @horizon, else: exposure

    exposure =
      if far <= breed.reach, do: exposure + breed.far * @horizon * if(held, do: 0.4, else: 1), else: exposure

    exposure(foes, places, at, exposure, nearest)
  end

  defp exposure([], [], _, exposure, nearest), do: {exposure, nearest}

  # Where a foe is after some steps towards a tile.
  defp approach(at, _, 0), do: at

  defp approach({x, y} = at, {tx, ty} = tile, steps) do
    {dx, dy} = {tx - x, ty - y}

    cond do
      max(abs(dx), abs(dy)) <= 1 -> at
      abs(dx) >= abs(dy) -> approach({x + sign(dx), y}, tile, steps - 1)
      true -> approach({x, y + sign(dy)}, tile, steps - 1)
    end
  end
end
