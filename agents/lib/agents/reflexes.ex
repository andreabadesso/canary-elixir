defmodule Agents.Reflexes do
  @moduledoc """
  What a character does by itself, without anybody thinking: potions, healing spells,
  food, and hitting back at what bites it, with a spell where the weapon does nothing.
  """
  alias Agents.{Acts, Arms, Guide, Senses, Spot}

  # Least level, words and below how much health in per cent, strongest first.
  @knight [{80, "exura gran ico", 72}, {8, "exura ico", 72}, {1, "exura infir ico", 72}]
  @common [{20, "exura gran", 72}, {8, "exura", 72}, {1, "exura infir", 72}]
  @paladin [{35, "exura san", 72} | @common]
  @caster [{30, "exura vita", 50} | @common]

  # Who may drink what: least level and vocations. The strong ones first.
  @spirit [{23374, 130, [:paladin, :monk]}, {7642, 80, [:paladin, :monk]}]
  @health [
    {23375, 200, [:knight]},
    {7643, 130, [:knight]},
    {239, 80, [:knight]},
    {236, 50, [:knight, :paladin, :monk]},
    {266, 0, :all},
    {7876, 0, :all}
  ]
  @mana [
    {23373, 130, [:caster]},
    {238, 80, [:caster, :paladin, :monk]},
    {237, 50, :all},
    {268, 0, :all}
  ]
  @health_below 45
  # So little mana, in per cent, is as good as none.
  @spent 10
  @between 1_100
  @between_strikes 2_100
  @meals 45_000

  @doc "When each of them was done last; `now` is any clock in milliseconds."
  def rested(now), do: %{spell: now, potion: now, meal: now, strike: now, hit: now - 60_000}

  @doc """
  What it does and when, `heal` and `mana` in the order they are tried, each below so many
  per cent. `me["reflexes"]` has the ones whoever plays it wants otherwise.
  """
  def rules(me) do
    kind = kind(me["vocation"])
    potions = if(kind == :paladin, do: @spirit, else: []) ++ @health
    spells = for {level, words, below} <- spells(kind), me["level"] >= level, do: %{below: below, spell: words}
    mana_below = if kind == :caster, do: 45, else: 20

    %{
      heal: for({id, _, _} <- potions, do: %{below: @health_below, item: id}) ++ spells,
      mana: for({id, _, _} <- @mana, do: %{below: mana_below, item: id}),
      eat: true,
      retaliate: true
    }
    |> Map.merge(me["reflexes"] || %{})
  end

  @doc """
  The orders for this moment, `{op, args}`, and the clocks after them. Whoever is
  `:walking` hits nobody back, and with a `:brain` in charge only meals are left to do.
  """
  def react(%{"hp" => hp}, clocks, _, _) when hp <= 0, do: {[], clocks}

  def react(me, clocks, now, doing) do
    clocks = shielded(me, clocks, now)
    rules = rules(me)

    reflexes =
      case doing do
        :brain -> [&eat/4]
        :walking -> [&drink/4, &heal/4, &eat/4, &strike/4]
        :nothing -> [&drink/4, &heal/4, &eat/4, &strike/4, &hit_back/4]
      end

    Enum.reduce(reflexes, {[], clocks}, fn reflex, {orders, clocks} ->
      case reflex.(me, rules, clocks, now) do
        {order, changed} -> {orders ++ [order], Map.merge(clocks, changed)}
        _ -> {orders, clocks}
      end
    end)
  end

  # A mana shield takes the blows without a loss of health to notice them by.
  defp shielded(me, clocks, now) do
    if "mana_shield" in me["conditions"] and "in_fight" in me["conditions"] and
         Enum.any?(Senses.enemies(me), &(&1["distance"] <= 4)),
       do: %{clocks | hit: max(clocks.hit, now - 5_000)},
       else: clocks
  end

  defp drink(me, rules, clocks, now) when now >= clocks.potion do
    potion =
      first(rules.heal, health(me), me) ||
        (me["maxMana"] > 0 && now - clocks.hit < 10_000 &&
           first(rules.mana, me["mana"] * 100 / me["maxMana"], me))

    potion && {{"useOn", %{item: %{id: potion}, target: %{self: true}}}, %{potion: now + @between}}
  end

  defp drink(_, _, _, _), do: nil

  @doc "How many potions for its health it carries and may drink."
  def health_potions(me) do
    Enum.sum_by(
      me["carried"],
      &if(List.keymember?(@spirit ++ @health, &1.id, 0) and may_drink?(&1.id, me), do: &1.count, else: 0)
    )
  end

  @doc "Whether it fights with a wand or a rod and has neither mana left for it nor a potion."
  def spent?(me) do
    wand? = Enum.any?(me["worn"], &(&1 =~ ~r/\b(wand|rod)\b/))
    wand? and me["mana"] < me["maxMana"] * @spent / 100 and mana_potion(me) == nil
  end

  @doc "The best mana potion it carries and may drink, or nil."
  def mana_potion(me), do: first(rules(me).mana, 0, me)

  # One it may not drink yet keeps it from no other.
  defp first(potions, percent, me) do
    Enum.find_value(potions, fn rule ->
      id = rule[:item]
      id && percent < rule.below && may_drink?(id, me) && Acts.count(me, id) > 0 && id
    end)
  end

  defp may_drink?(id, me) do
    case List.keyfind(@spirit ++ @health ++ @mana, id, 0) do
      {_, level, who} -> me["level"] >= level and (who == :all or kind(me["vocation"]) in who)
      nil -> true
    end
  end

  defp heal(me, rules, clocks, now) when now >= clocks.spell do
    spell =
      Enum.find_value(rules.heal, fn rule ->
        words = rule[:spell]
        words && health(me) < rule.below && me["mana"] >= Guide.mana(words) && words
      end)

    spell && {{"say", %{text: spell}}, %{spell: now + @between}}
  end

  defp heal(_, _, _, _), do: nil

  defp eat(me, rules, clocks, now) do
    if rules.eat and now >= clocks.meal and (me["hp"] < me["maxHp"] or me["mana"] < me["maxMana"]) do
      food = Enum.find(me["carried"], &Guide.food?(&1.id))
      # Without food it asks again when there may be some.
      food && {{"use", %{item: %{id: food.id}}}, %{meal: now + @meals}}
    end
  end

  # Only for whom its player asked for it: `strike: true` among the changed reflexes. Whoever
  # plays it casts for the damage; this is for a weapon that does none.
  defp strike(%{"reflexes" => %{strike: true}} = me, _, clocks, now) when now >= clocks.strike do
    foe = Senses.creature(me, me["target"])

    if foe && foe["kind"] == "monster" && Spot.distance(Spot.at(foe), Spot.at(me["pos"])) <= 3 &&
         Arms.idle?(me, foe["name"]) do
      spell = Enum.find(Arms.spells(me, foe["name"]), &(me["mana"] >= Guide.mana(&1)))
      spell && {{"say", %{text: spell}}, %{strike: now + @between_strikes}}
    end
  end

  defp strike(_, _, _, _), do: nil

  defp hit_back(me, rules, clocks, now) do
    if rules.retaliate and !me["target"] and now - clocks.hit < 2_500 do
      with %{"distance" => 1, "id" => id} <- List.first(Senses.enemies(me)),
           do: {{"attack", %{creature: id}}, %{hit: now - 60_000}}
    end
  end

  defp health(me), do: me["hp"] * 100 / me["maxHp"]

  defp spells(:knight), do: @knight
  defp spells(:paladin), do: @paladin
  defp spells(:caster), do: @caster
  defp spells(:none), do: []
  defp spells(_), do: @common

  defp kind(vocation) do
    vocation = String.downcase(vocation)

    cond do
      vocation =~ "knight" -> :knight
      vocation =~ "paladin" -> :paladin
      vocation =~ "sorcerer" or vocation =~ "druid" -> :caster
      vocation =~ "monk" -> :monk
      true -> :none
    end
  end
end
