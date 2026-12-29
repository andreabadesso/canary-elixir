defmodule Agents.Hunting.Arsenal do
  @moduledoc """
  What a hunter can throw at monsters, with the shapes and formulas of the server's own
  spell files. The brain and the simulator read the same table, so a change here changes
  both.

  A blow is aimed as a `:wave` in front of the caster, `:around` the caster, a `:throw`
  at a tile in range or a `:bolt` at a single creature. Tiles of a shape are offsets
  from the caster, who faces north; the other sides are rotations.
  """

  @furthest 7
  @across 2 * @furthest + 1

  # North, east, south, west: the numbers the server uses to turn around.
  @sides [{0, -1}, {1, 0}, {0, 1}, {-1, 0}]
  def sides, do: @sides

  rows = fn widths ->
    for {width, row} <- Enum.with_index(widths, 1), step <- 0..(width - 1), do: {step - div(width - 1, 2), -row}
  end

  disc = fn reach, corner -> for y <- -reach..reach, x <- -reach..reach, abs(x) + abs(y) <= corner, do: {x, y} end

  here = [{0, 0}]
  ball = disc.(3, 4)
  around = disc.(1, 2) -- here
  strike = {:magic, 1.403, 8, 2.203, 13}

  spell = fn name, roles, level, mana, seconds, element, aim, range, shape, power ->
    %{
      name: name,
      roles: roles,
      level: level,
      mana: mana,
      gold: 0,
      cooldown: seconds * 1000,
      element: element,
      aim: aim,
      range: range,
      shape: shape,
      power: power
    }
  end

  rune = fn name, level, gold, element, aim, shape, power ->
    %{
      name: name,
      roles: [:mage, :druid],
      level: level,
      mana: 0,
      gold: gold,
      cooldown: 2000,
      element: element,
      aim: aim,
      range: 7,
      shape: shape,
      power: power
    }
  end

  blows = [
    spell.("exevo gran mas vis", [:mage], 55, 600, 40, :energy, :around, 0, disc.(6, 6), {:magic, 7, 0, 14, 0}),
    spell.("exevo vis hur", [:mage], 38, 170, 8, :energy, :wave, 0, rows.([1, 3, 3, 3]), {:magic, 4.5, 0, 9, 0}),
    spell.(
      "exevo gran vis lux",
      [:mage],
      29,
      110,
      6,
      :energy,
      :wave,
      0,
      rows.([1, 1, 1, 1, 1, 1, 1]),
      {:magic, 4, 0, 7, 0}
    ),
    spell.("exevo vis lux", [:mage], 23, 40, 4, :energy, :wave, 0, rows.([1, 1, 1, 1]), {:magic, 1.8, 11, 3, 19}),
    spell.(
      "exevo gran flam hur",
      [:mage],
      38,
      120,
      4,
      :fire,
      :wave,
      0,
      rows.([1, 3, 3, 3]),
      {:magic, 2.8, 16, 4.4, 28}
    ),
    spell.("exori amp vis", [:mage], 55, 60, 8, :energy, :bolt, 4, here, {:magic, 2.2, 12, 3.4, 21}),
    spell.("exori mort", [:mage], 16, 20, 2, :death, :bolt, 3, here, strike),
    spell.("exori flam", [:mage], 14, 20, 2, :fire, :bolt, 3, here, strike),
    spell.("exori vis", [:mage], 12, 20, 2, :energy, :bolt, 3, here, strike),
    spell.("exevo tera hur", [:druid], 38, 170, 4, :earth, :wave, 0, rows.([1, 3, 3, 3]), {:magic, 3.5, 0, 7, 0}),
    spell.("exevo gran frigo hur", [:druid], 40, 170, 8, :ice, :wave, 0, rows.([3, 3]), {:magic, 4.5, 20, 7.6, 48}),
    spell.("exevo frigo hur", [:druid], 18, 25, 4, :ice, :wave, 0, rows.([3, 3, 5]), {:magic, 0.81, 4, 2, 12}),
    spell.("exori frigo", [:mage, :druid], 15, 20, 2, :ice, :bolt, 3, here, strike),
    spell.("exori tera", [:mage, :druid], 13, 20, 2, :earth, :bolt, 3, here, strike),
    spell.("exori", [:knight], 35, 115, 4, :physical, :around, 0, around, {:swing, 1, 0.5, 1.5, 1.1}),
    spell.("exori gran", [:knight], 90, 340, 6, :physical, :around, 0, around, {:swing, 2, 1.1, 3, 1.1}),
    spell.("exori mas", [:knight], 33, 160, 8, :physical, :around, 0, ball, {:swing, 1, 0.5, 1.1, 1.28}),
    spell.("exori ico", [:knight], 16, 30, 6, :physical, :bolt, 1, here, :brutal),
    spell.("exori hur", [:knight], 28, 40, 6, :physical, :bolt, 5, here, :throw),
    spell.("exori mas pug", [:monk], 35, 110, 4, :physical, :around, 0, around, {:fist, 58.5, 71.5}),
    spell.("exori pug", [:monk], 14, 30, 4, :physical, :bolt, 1, here, {:fist, 72, 88}),
    spell.("exevo mas san", [:paladin], 50, 160, 4, :holy, :around, 0, ball, {:magic, 4, 0, 6, 0}),
    spell.("exori san", [:paladin], 40, 20, 2, :holy, :bolt, 4, here, {:magic, 1.79, 11, 3, 18}),
    spell.("exori con", [:paladin], 23, 25, 2, :physical, :bolt, 7, here, :spear),
    rune.("sudden death rune", 45, 162, :death, :bolt, here, {:magic, 4.605, 28, 7.395, 46}),
    rune.("avalanche rune", 30, 64, :ice, :throw, ball, {:magic, 1.2, 7, 2.8, 17}),
    rune.("great fireball rune", 30, 64, :fire, :throw, ball, {:magic, 1.2, 7, 2.8, 17})
  ]

  turned = fn
    {x, y}, 0 -> {x, y}
    {x, y}, 1 -> {-y, x}
    {x, y}, 2 -> {-x, -y}
    {x, y}, 3 -> {y, -x}
  end

  # The same shapes as a square of yes and no around the caster, for looking up a tile at once.
  mask = fn tiles ->
    true = Enum.all?(tiles, fn {x, y} -> max(abs(x), abs(y)) <= @furthest end)
    set = MapSet.new(tiles)

    for y <- -@furthest..@furthest,
        x <- -@furthest..@furthest,
        into: <<>>,
        do: if({x, y} in set, do: <<1>>, else: <<0>>)
  end

  # All sides in one: bit 0 for the first, bit 3 for the last.
  sides = fn masks ->
    for i <- 0..(byte_size(hd(masks)) - 1),
        into: <<>>,
        do: <<masks |> Enum.with_index() |> Enum.sum_by(fn {mask, side} -> :binary.at(mask, i) * 2 ** side end)>>
  end

  blows =
    for blow <- blows do
      facing =
        if blow.aim == :wave, do: for(side <- 0..3, do: Enum.map(blow.shape, &turned.(&1, side))), else: [blow.shape]

      masks = Enum.map(facing, mask)
      Map.merge(blow, %{facing: List.to_tuple(facing), masks: List.to_tuple(masks), sides: sides.(masks)})
    end

  @blows blows
  def blows, do: @blows

  @blows_of Map.new([:mage, :druid, :paladin, :knight, :monk], fn role ->
              {role, Enum.filter(blows, &(role in &1.roles))}
            end)
  @doc "The blows of one vocation, whatever its level."
  def blows(role), do: Map.fetch!(@blows_of, role)

  @doc "Whether a mask reaches the tile that lies `dx, dy` from the caster."
  def covers?(mask, dx, dy) when dx in -@furthest..@furthest and dy in -@furthest..@furthest,
    do: :binary.at(mask, (dy + @furthest) * @across + dx + @furthest) == 1

  def covers?(_, _, _), do: false

  @doc "The sides from which the tile that lies `dx, dy` from the caster is reached, a bit for each, from what a blow has as `sides`."
  def sides(sides, dx, dy) when dx in -@furthest..@furthest and dy in -@furthest..@furthest,
    do: :binary.at(sides, (dy + @furthest) * @across + dx + @furthest)

  def sides(_, _, _), do: 0

  @doc "The least and the most a blow or a heal does: with the magic level, or a weapon skill and the weapon's attack."
  def power({:magic, low, low_plus, high, high_plus}, level, magic, _),
    do: {level / 5 + magic * low + low_plus, level / 5 + magic * high + high_plus}

  def power({:swing, weight, low, high, factor}, level, skill, attack) do
    force = skill + weight * attack
    {(level / 5 + force * low) * factor, (level / 5 + force * high) * factor}
  end

  def power(:brutal, level, skill, attack),
    do: {(skill * attack * 0.02 + 4 + level / 5) * 1.28, (skill * attack * 0.04 + 9 + level / 5) * 1.28}

  def power(:throw, level, skill, attack),
    do: {(level / 5 + (skill + attack) / 3) * 1.28, (level / 5 + skill + attack) * 1.28}

  def power({:fist, low, high}, level, skill, attack),
    do: {low * (skill / 100) * (attack / 10) + level / 5, high * (skill / 100) * (attack / 10) + level / 5}

  def power(:spear, level, skill, _), do: {level / 5 + (skill + 25) / 3, level / 5 + skill + 25}

  # ---- healing and help

  vita = %{words: "exura vita", level: 30, mana: 160, power: {:magic, 6.8, 42, 12.9, 90}}
  gran = %{words: "exura gran", level: 20, mana: 70, power: {:magic, 3.184, 20, 5.59, 35}}

  @heals %{
    mage: [vita, gran],
    druid: [vita, gran],
    paladin: [%{words: "exura san", level: 35, mana: 160, power: {:magic, 7.22, 44, 12.79, 79}}, gran],
    knight: [%{words: "exura ico", level: 8, mana: 40, power: {:magic, 4, 25, 7.95, 51}}],
    monk: [gran]
  }
  def heals(role), do: Map.fetch!(@heals, role)
  def friend_heal, do: %{words: "exura sio", level: 18, mana: 120, range: 7, power: {:magic, 10, 3, 14, 5}}

  def haste(role) when role in [:mage, :druid], do: %{words: "utani gran hur", mana: 100, factor: 1.7}
  def haste(_), do: %{words: "utani hur", mana: 60, factor: 1.3}

  def shield, do: %{words: "utamo vita", level: 14, mana: 50, cooldown: 14_000, lasts: 180_000}
  @doc "Damage a fresh mana shield takes before it breaks, as in the server's magic_shield.lua."
  def shield_holds(level, magic, max_mana), do: min(max_mana, 300 + 7.6 * level + 7 * magic)
  def challenge, do: %{words: "exeta res", level: 20, mana: 30}

  # Best first: a person on autopilot carries better potions than the companions are given.
  potion = fn name, of, level, low, high, gold ->
    %{name: name, of: of, level: level, low: low, high: high, gold: gold}
  end

  plain_mana = potion.("mana potion", :mana, 1, 75, 125, 56)
  strong_mana = potion.("strong mana potion", :mana, 50, 115, 185, 108)
  great_mana = potion.("great mana potion", :mana, 80, 150, 250, 158)
  ultimate_mana = potion.("ultimate mana potion", :mana, 130, 425, 575, 488)

  health = [
    potion.("strong health potion", :health, 50, 250, 350, 115),
    potion.("health potion", :health, 1, 125, 175, 50)
  ]

  knight_health =
    [
      potion.("supreme health potion", :health, 200, 875, 1125, 650),
      potion.("ultimate health potion", :health, 130, 650, 850, 379),
      potion.("great health potion", :health, 80, 425, 575, 225)
    ] ++ health

  # They give mana as well, but are drunk for the health.
  spirit = [
    potion.("ultimate spirit potion", :health, 130, 420, 580, 488),
    potion.("great spirit potion", :health, 80, 250, 350, 254)
  ]

  caster_mana = [ultimate_mana, great_mana, strong_mana, plain_mana]

  @potions %{
    mage: caster_mana,
    druid: caster_mana,
    paladin: spirit ++ health ++ [great_mana, strong_mana, plain_mana],
    knight: knight_health ++ [strong_mana, plain_mana],
    monk: health ++ [strong_mana, plain_mana]
  }
  def potions(role), do: Map.fetch!(@potions, role)

  @doc "Milliseconds a tile takes, from the server's walking formula."
  def step_ms(speed, ground \\ 150) do
    pace = max(1, floor(857.36 * :math.log(speed + 261.29) - 4795.01 + 0.5))
    ceil(div(1000 * ground, pace) / 50) * 50
  end
end
