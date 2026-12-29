defmodule Agents.Outfit do
  @moduledoc """
  What the synthetic players are given when they have lost it: the clothes and weapons of
  the companions for hire (`gateway/src/hunt/roster.ts`), tools and a few supplies.
  """

  alias Agents.{Acts, Arms, Club, Guide, Reflexes}

  # Each piece with the level it is for, as `{level, item}`.
  @haste [{0, 3552}, {30, 3079}]
  @plate %{
    head: [{0, 3351}, {30, 3385}, {60, 3392}, {80, 3365}],
    armor: [{0, 3357}, {25, 3370}, {40, 3381}, {60, 3366}, {120, 16110}],
    legs: [{0, 3557}, {25, 3371}, {60, 3364}],
    feet: @haste
  }
  @cloth %{
    head: [{0, 3574}, {40, 3210}, {200, 27647}],
    armor: [{0, 3567}, {40, 8043}, {100, 11687}, {180, 29423}, {200, 22536}],
    legs: [{0, 645}, {180, 32618}, {200, 27649}],
    feet: @haste
  }
  @focus [{0, 3059}, {30, 8072}, {40, 8073}, {180, 29420}, {220, 34153}]
  @gear %{
    knight: %{
      head: @plate.head ++ [{150, 16109}, {230, 31577}],
      armor: @plate.armor ++ [{200, 13993}, {250, 36663}, {300, 28719}],
      legs: @plate.legs ++ [{185, 13999}, {270, 40589}, {300, 28720}],
      feet: @haste ++ [{220, 30394}],
      left: [{0, 3316}, {20, 3323}, {25, 3318}, {40, 14040}, {60, 7389}, {80, 13991}, {130, 8097}, {220, 30398}],
      right: [{0, 3425}, {30, 3436}, {60, 3414}, {100, 3423}, {130, 14000}, {200, 27650}, {250, 34154}, {300, 28722}]
    },
    paladin: %{
      head: @plate.head ++ [{100, 11689}, {230, 34156}, {250, 44636}, {300, 49532}],
      armor: @plate.armor ++ [{200, 27648}],
      legs: @plate.legs ++ [{150, 16111}, {225, 32617}, {270, 51265}, {300, 28720}],
      feet: @haste,
      left: [{0, 3350}, {50, 8027}, {80, 8026}, {150, 35518}, {250, 20084}],
      right: [{0, 35562}]
    },
    druid:
      Map.merge(@cloth, %{
        armor: @cloth.armor ++ [{300, 39165}],
        legs: @cloth.legs ++ [{300, 40595}],
        left: [
          {0, 3066},
          {13, 3070},
          {19, 3069},
          {22, 8083},
          {26, 3065},
          {33, 3067},
          {37, 8084},
          {42, 8082},
          {65, 16117},
          {150, 35521},
          {220, 30400}
        ],
        right: @focus
      }),
    sorcerer:
      Map.merge(@cloth, %{
        legs: @cloth.legs ++ [{300, 39166}],
        left: [
          {0, 3074},
          {13, 3075},
          {19, 3072},
          {26, 3073},
          {33, 3071},
          {37, 8092},
          {42, 8094},
          {65, 16096},
          {150, 35522},
          {220, 34152},
          {270, 30399}
        ],
        right: @focus
      }),
    monk: Map.put(@cloth, :left, [{0, 50181}, {20, 50271}])
  }
  @backpack 2854

  @health [{0, 266}, {50, 236}]
  @mana [{0, 268}, {50, 237}]
  @potions %{
    knight: [@health ++ [{80, 239}, {130, 7643}, {200, 23375}], @mana],
    paladin: [@health ++ [{80, 7642}, {130, 23374}], @mana ++ [{80, 238}]],
    druid: [@mana ++ [{80, 238}, {130, 23373}]],
    sorcerer: [@mana ++ [{80, 238}, {130, 23373}]],
    monk: [@health, @mana]
  }
  @rope 3003
  @shovel 3457
  @light_shovel 5710
  @health_potion 266
  # The only arrows the hunt counts and buys.
  @arrow 3447
  @meat 3577

  # Below this it cannot buy what it needs, and below so much health it needs food.
  @poor 300
  @hungry 60
  @few_arrows 25

  @doc """
  Whether somebody cannot go on and has no money to change that: out of potions, of
  arrows, of mana for the wand, or hurt with nothing to eat.
  """
  def destitute?(me) do
    hurt? = me["hp"] < me["maxHp"] * @hungry / 100
    fed? = Enum.any?(me["carried"], &Guide.food?(&1.id))
    ammunition = Arms.ammunition(me)

    me["gold"] + me["bank"] < @poor and
      (Reflexes.health_potions(me) == 0 or Club.spent?(me) or (hurt? and not fed?) or
         (ammunition != nil and Acts.count(me, ammunition) < @few_arrows))
  end

  @doc "What to wear, by the names the world has for the places on a body."
  def gear(vocation, level) do
    @gear[vocation]
    |> Map.new(fn {slot, pieces} -> {slot, pick(pieces, level)} end)
    |> Map.put(:backpack, @backpack)
  end

  @doc "Only what to carry things in."
  def pack, do: %{backpack: @backpack}

  @doc "What to have along, for somebody who carries `carried`: rope, shovel, potions, arrows, food."
  def bag(vocation, level, carried) do
    shovel = if Enum.any?(carried, &(&1.id == @light_shovel)), do: [], else: [%{id: @shovel, count: 1}]
    potions = for tiers <- @potions[vocation], do: %{id: pick(tiers, level), count: 20}
    arrows = if vocation == :paladin, do: [%{id: @arrow, count: 200, quiver: true}], else: []

    [%{id: @rope, count: 1}] ++
      shovel ++ [%{id: @health_potion, count: 20}] ++ potions ++ arrows ++ [%{id: @meat, count: 20}]
  end

  defp pick(tiers, level), do: tiers |> Enum.filter(&(elem(&1, 0) <= level)) |> List.last() |> elem(1)
end
