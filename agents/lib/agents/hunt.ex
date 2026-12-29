defmodule Agents.Hunt do
  @moduledoc """
  Hunts around a place: walks from den to den, fights what it finds, and goes to town
  for food, potions and arrows when they run out, or to sell when the bag is heavy. Runs
  in a process of its own until the time is up or it is stopped.
  """
  require Logger
  alias Agents.{Acts, Arms, Body, Clock, Club, Gear, Guide, Loot, Reflexes, Senses, Shop, Spear, Spot, Tidy, Walk}

  @radius 18
  @sight 6
  @reserve 40
  # Below this it falls back, and above this it is fit again, in per cent of health.
  @retreat 45
  @fit 70
  # Or when it would not last so many seconds among those next to it.
  @lasting 5
  # So far it runs, for so long at most, in tiles and milliseconds; and the places without
  # monsters it remembers for that.
  @away 16
  @run 15_000
  @quiet_places 12
  # The way to a hunting ground is not worth more retreats than that.
  @retreats 3
  @least_capacity 20
  # Whoever makes the bag lighter makes it lighter by enough for a while.
  @room 60
  @between_spells 2_100
  @hungry_after 20_000
  # With fewer arrows it goes to town: it has to shoot its way out of the cave, too.
  @last_arrows 25
  # A trip to town for arrows is worth it with this much.
  @arrow_money 200
  @between_loads 15_000
  @between_tidies 5_000
  # Without potions it goes to town, if there is money for a few; and what it buys then.
  @few_potions 5
  @potions 15
  @potion_price 60
  @well_off 1_000
  # How far it goes to sell anything at all.
  @in_reach 250
  # What the boats there and back may cost.
  @passage 500
  # Within so many tiles it is the same place that a walk was blocked at.
  @same_place 3

  @doc """
  Until the time is up: `{:over, reason}`, or `{:error, reason}`, which is
  `{:helpless, monster}` when it had to leave because nothing it has hurts such a monster,
  and `:too_dangerous` when it had to turn back on the way too often. It exits with
  `:stuck` when it got no further at the same place twice, wherever it wanted to go.
  """
  def run(name, at, minutes, spells) do
    me = Body.look_in_bags(name)
    me = if Tidy.untidy?(me), do: Tidy.tidy(name), else: me
    me = armed(name, me)

    hunt = %{
      name: name,
      center: at,
      spells: spells,
      over: Clock.now() + minutes * 60_000,
      # Creatures out of reach, and until when.
      ignored: %{},
      gear: me["worn"],
      ammunition: Spear.ammunition(me),
      # None once there was no money for more: then it uses what is left.
      last_arrows: @last_arrows,
      loaded_at: Clock.now() - @between_loads,
      tidied_at: Clock.now(),
      # A trip to town did not make the bag lighter.
      unsold: false,
      # Nor did it make room in it: one trip for that is enough.
      crowded: false,
      # The last places without monsters, newest first.
      quiet: [Spot.at(me["pos"])],
      retreats: 0,
      # It was in town for potions already, and has none.
      dry: false,
      # Health that has not moved, and since when.
      still: nil,
      tour: [],
      step: 0,
      failures: 0
    }

    crowded? = crowded?(hunt, me)
    hunt = %{hunt | crowded: crowded?}

    needy? =
      me["hp"] < me["maxHp"] * 0.4 or heavy?(me) or without_ammunition?(hunt, me) or without_potions?(hunt, me) or
        crowded? or Gear.affordable?(me)

    # Loaded before the way there, and to town: monsters on it have to be shot, too.
    hunt = load(hunt)

    with {_, %{} = hunt} <- if(needy?, do: restock(hunt), else: {:ok, hunt}),
         {:ok, hunt} <- if(near?(me, at), do: {:ok, hunt}, else: travel(hunt)) do
      tour = Guide.tour(at, @radius)
      patrol(%{hunt | tour: if(tour == [], do: [at], else: tour)})
    end
  end

  # To the hunting ground. What stands in a narrow way is fought like any other prey, and
  # then the walk goes on.
  defp travel(hunt) do
    case Walk.to(hunt.name, hunt.center, reach: 3, until: &(losing?(&1) and Acts.foe(&1, 3) != nil)) do
      :ok ->
        {:ok, %{hunt | retreats: 0}}

      :halted when hunt.retreats >= @retreats ->
        {:error, :too_dangerous}

      :halted ->
        hunt = retreat(hunt, Body.see(hunt.name))
        travel(%{hunt | retreats: hunt.retreats + 1})

      {:error, :blocked} = blocked ->
        me = armed(hunt.name, Body.see(hunt.name))
        prey = prey(hunt, me)

        cond do
          monster = helpless(me) -> {:error, {:helpless, monster}}
          prey == nil or Clock.now() > hunt.over -> tried(hunt.name, blocked)
          true -> hunt |> fight(prey) |> travel()
        end

      error ->
        error
    end
  end

  @doc "The kind of monster beside it that nothing it has hurts, or nil."
  def helpless(me) do
    Enum.find_value(Senses.enemies(me), fn foe ->
      foe["distance"] <= 1 and Arms.helpless?(me, foe["name"]) and foe["name"]
    end) || nil
  end

  defp near?(me, {x, y, z}) do
    {mx, my, mz} = Spot.at(me["pos"])
    abs(mx - x) + abs(my - y) <= 6 and mz == z
  end

  # Whoever throws spears earns the money for arrows first.
  defp without_ammunition?(hunt, me, enough \\ 0) do
    hunt.ammunition != nil and Acts.count(me, hunt.ammunition) <= enough and
      not (Spear.held?(me) and me["gold"] + me["bank"] < @arrow_money)
  end

  defp heavy?(me), do: me["cap"] < @least_capacity

  # No place for gold, but something to sell.
  defp crowded?(hunt, me), do: not hunt.crowded and Tidy.closed?(me) and loot(me, hunt.gear) != []

  defp without_potions?(hunt, me) do
    not hunt.dry and (Reflexes.health_potions(me) == 0 or Club.spent?(me)) and
      me["gold"] + me["bank"] >= @few_potions * @potion_price
  end

  # A bow only takes what is in the quiver; what is bought or given lands in the bag.
  defp load(%{ammunition: nil} = hunt), do: hunt

  defp load(hunt) do
    if Clock.now() - hunt.loaded_at < @between_loads do
      hunt
    else
      me = Body.look_in_bags(hunt.name)
      ammunition = Enum.find(me["carried"], &(&1.name == hunt.ammunition))

      if me["quiver"] == 0 and ammunition != nil do
        count = min(100, Acts.count(me, hunt.ammunition))
        Acts.act(hunt.name, "move", %{item: %{id: ammunition.id}, to: %{slot: "right_hand"}, count: count})
      end

      %{hunt | loaded_at: Clock.now()}
    end
  end

  # ---- the round

  defp patrol(hunt) do
    # Between two fights, too: some places are never quiet.
    {hunt, me} = tidy(hunt, Body.see(hunt.name))
    hunt = recovering(hunt, me)
    prey = prey(hunt, me)
    helpless = helpless(me)

    cond do
      Clock.now() > hunt.over ->
        {:over, "time is up"}

      helpless != nil ->
        {:error, {:helpless, helpless}}

      heavy?(me) and hunt.unsold ->
        {:over, "the bag is too heavy"}

      heavy?(me) or starving?(hunt) or without_ammunition?(hunt, me, hunt.last_arrows) or without_potions?(hunt, me) ->
        to_town(hunt, heavy?(me))

      # No money for it either.
      Club.spent?(me) ->
        {:over, "out of mana"}

      prey != nil ->
        hunt |> load() |> fight(prey) |> patrol()

      # Catch your breath: reflexes heal.
      me["hp"] < me["maxHp"] * 0.6 ->
        Process.sleep(1_500)
        patrol(quiet(hunt, me))

      true ->
        if crowded?(hunt, me),
          do: to_town(%{hunt | crowded: true}, false),
          else: hunt |> quiet(me) |> load() |> next_den()
    end
  end

  defp tidy(hunt, me) do
    me = armed(hunt.name, Club.put_away(hunt.name, me))

    if Clock.now() - hunt.tidied_at >= @between_tidies and Tidy.untidy?(me),
      do: {%{hunt | tidied_at: Clock.now()}, Tidy.tidy(hunt.name)},
      else: {hunt, me}
  end

  # With the bow as long as there is something to shoot, and with spears after that.
  defp armed(name, me), do: Spear.take_up(name, Spear.put_away(name, me))

  defp quiet(%{quiet: [last | _]} = hunt, me) do
    here = Spot.at(me["pos"])
    if Spot.distance(last, here) < 4, do: hunt, else: %{hunt | quiet: Enum.take([here | hunt.quiet], @quiet_places)}
  end

  defp to_town(hunt, heavy?) do
    with {supplied, %{} = hunt} <- restock(hunt) do
      if heavy?, do: lighten(hunt.name, hunt.gear)
      me = Body.see(hunt.name)
      unsold? = heavy? and heavy?(me)
      last_arrows = if without_ammunition?(hunt, me, hunt.last_arrows), do: 0, else: hunt.last_arrows

      if supplied == :ok or (heavy? and not unsold?),
        do: patrol(%{hunt | unsold: unsold?, last_arrows: last_arrows}),
        else: {:over, "out of supplies"}
    end
  end

  defp next_den(hunt) do
    den = Enum.at(hunt.tour, rem(hunt.step, length(hunt.tour)))
    hunt = %{hunt | step: hunt.step + 1}
    seen? = fn me -> match?(%{"distance" => far} when far <= @sight, prey(hunt, me)) or helpless(me) != nil end

    case tried(hunt.name, Walk.to(hunt.name, den, reach: 1, until: seen?)) do
      {:error, reason} when hunt.failures > length(hunt.tour) + 2 ->
        {:error, reason}

      {:error, _} ->
        Process.sleep(1_000)
        patrol(%{hunt | failures: hunt.failures + 1})

      _ ->
        if length(hunt.tour) == 1, do: Process.sleep(1_000)
        patrol(%{hunt | failures: 0})
    end
  end

  # A fed character regains health every few seconds; a hungry one stays where it is.
  defp recovering(hunt, %{"hp" => hp, "maxHp" => max}) do
    cond do
      hp >= max * @fit / 100 -> %{hunt | still: nil}
      match?({^hp, _}, hunt.still) -> hunt
      true -> %{hunt | still: {hp, Clock.now()}}
    end
  end

  defp starving?(%{still: nil}), do: false
  defp starving?(%{still: {_, since}}), do: Clock.now() - since > @hungry_after

  # ---- fighting

  defp prey(hunt, me) do
    Enum.find(Senses.enemies(me), fn foe ->
      foe["distance"] <= 7 and not ignored?(hunt, foe) and not Arms.helpless?(me, foe["name"])
    end)
  end

  defp ignored?(hunt, creature) do
    until = hunt.ignored[creature["id"]]
    until != nil and Clock.now() < until
  end

  defp ignore(hunt, id, ms), do: put_in(hunt.ignored[id], Clock.now() + ms)

  defp fight(hunt, prey) do
    case Acts.attack(hunt.name, prey["id"]) do
      {:ok, _} ->
        fight(hunt, prey["id"], %{
          began: Clock.now(),
          hurt: Clock.now(),
          hp: prey["hp"],
          cast: Clock.now() - @between_spells
        })

      {:error, _} ->
        ignore(hunt, prey["id"], 20_000)
    end
  end

  defp fight(hunt, id, round) do
    Process.sleep(250)
    me = Body.see(hunt.name)
    foe = Senses.creature(me, id)
    now = Clock.now()
    round = if foe && foe["hp"] < round.hp, do: %{round | hp: foe["hp"], hurt: now}, else: round

    cond do
      foe == nil ->
        hunt

      losing?(me) ->
        retreat(hunt, me)

      # Out of reach.
      now - round.hurt > 12_000 or now - round.began > 90_000 ->
        Acts.stop(hunt.name)
        ignore(hunt, id, 60_000)

      true ->
        Acts.turn_on(hunt.name, me, foe)
        fight(hunt, id, %{round | cast: cast(hunt.name, me, foe, hunt.spells, round.cast)})
    end
  end

  @doc "Casts at a foe when it is time and there is mana to spare; answers when it last did."
  def cast(name, me, foe, spells, last) do
    now = Clock.now()

    cond do
      now - last <= @between_spells ->
        last

      # Among many, the fight is over sooner than the same mana could heal.
      words = Arms.sweep(me) ->
        Acts.cast(name, [words | strikes(me, foe, spells)])
        now

      (words = strikes(me, foe, spells)) != [] ->
        Acts.cast(name, words)
        now

      true ->
        last
    end
  end

  # At one foe, with mana to spare. Where the weapon does nothing, the reflexes cast already.
  defp strikes(me, foe, spells) do
    if me["mana"] > me["maxMana"] * @reserve / 100 and Spot.distance(Spot.at(foe), Spot.at(me["pos"])) <= 3 and
         not Arms.idle?(me, foe["name"]),
       do: Arms.hurting(spells, foe["name"]),
       else: []
  end

  # Little health is left, or little for so many at once, and there is a way out. Without
  # one, only the next dead monster opens it: whoever lets go of it to run gets nowhere.
  defp losing?(me) do
    pressing = for %{"distance" => far, "name" => name} <- Senses.enemies(me), far <= 2, do: name
    least = Enum.sum_by(pressing, &Guide.danger(%{&1 => 1})) * @lasting
    me["hp"] < max(me["maxHp"] * @retreat / 100, min(least, me["maxHp"] * @fit / 100)) and not surrounded?(me)
  end

  # Somebody or a wall on every side.
  defp surrounded?(me) do
    {x, y, z} = here = Spot.at(me["pos"])
    taken = MapSet.new(me["creatures"], &Spot.at/1)
    around = for dx <- -1..1, dy <- -1..1, at = {x + dx, y + dy, z}, at != here, do: at
    Enum.all?(around, &(&1 in taken or Atlas.cell(Atlas.shared(), &1) == :blocked))
  end

  defp retreat(hunt, me) do
    Acts.stop(hunt.name)
    # So far away that the pack does not come along.
    if Acts.foe(me, 3), do: Walk.to(hunt.name, refuge(hunt, me), reach: 1, timeout: @run)
    breathe(hunt, Clock.now() + 90_000)
  end

  defp refuge(hunt, me) do
    here = Spot.at(me["pos"])
    Enum.find(hunt.quiet, List.last(hunt.quiet), &(Spot.distance(&1, here) >= @away))
  end

  defp breathe(hunt, until) do
    me = Body.see(hunt.name)
    hunt = recovering(hunt, me)

    if me["hp"] < me["maxHp"] * @fit / 100 and Clock.now() < until and !starving?(hunt) and !Acts.foe(me, 1) do
      Process.sleep(1_000)
      breathe(hunt, until)
    else
      hunt
    end
  end

  # ---- to town and back: `{:ok, hunt}`, `{:poor, hunt}` when it came back without what
  # it needs, or `{:error, reason}`

  defp restock(hunt) do
    Tidy.tidy(hunt.name)
    Club.take_up(hunt.name)
    armed(hunt.name, Body.look_in_bags(hunt.name))
    Gear.wear(hunt.name)
    sell_loot(hunt.name, hunt.gear, @in_reach)
    # Potions first: they are what makes the way back safe when money is short. Without
    # mana a mage has no weapon.
    if Club.spent?(Body.see(hunt.name)), do: buy_potions(hunt.name, "mana potion")
    buy_potions(hunt.name, "health potion")
    if hunt.ammunition, do: buy(hunt.name, hunt.ammunition, 200)
    buy(hunt.name, "meat", 10)
    drink(hunt.name, 5)
    # With potions for the way.
    sell_far(hunt.name, hunt.gear, @in_reach)
    tried(hunt.name, Gear.improve(hunt.name))
    armed(hunt.name, Club.put_away(hunt.name, Body.look_in_bags(hunt.name)))
    hunt = %{hunt | dry: Reflexes.health_potions(Body.see(hunt.name)) == 0}
    # What was bought is in the bag.
    hunt = load(%{hunt | loaded_at: Clock.now() - @between_loads})
    recover(hunt, Clock.now() + 10 * 60_000)

    with {:ok, hunt} <- travel(hunt) do
      me = Body.look_in_bags(hunt.name)
      supplied? = Acts.count(me, "meat") > 0 and not without_ammunition?(hunt, me)
      {if(supplied?, do: :ok, else: :poor), %{hunt | still: nil}}
    end
  end

  # The merchants are all behind the same wolf: the second walk that ends there is the last.
  defp tried(name, {:error, :blocked} = blocked) do
    here = Spot.at(Body.see(name)["pos"])
    before = Process.put({__MODULE__, :blocked}, here)
    if before && Spot.distance(before, here) <= @same_place, do: exit(:stuck), else: blocked
  end

  defp tried(_, result) do
    if result == :ok, do: Process.delete({__MODULE__, :blocked})
    result
  end

  # Not for all the money: arrows and food cost something, too.
  defp potions(me), do: (me["gold"] + me["bank"]) |> div(2 * @potion_price) |> min(@potions) |> max(@few_potions)

  @doc "Sells what it carries but does not use, to merchants less than `within` tiles away."
  def sell_loot(name, gear, within) do
    me = Body.see(name)
    here = Spot.at(me["pos"])
    worthless = Enum.filter(Tidy.flasks(me), &(Guide.buyers(&1.name, here) == []))
    if worthless != [], do: Tidy.throw_away(name, worthless)
    for {npc, items} <- name |> for_sale(gear) |> Loot.near(within), do: tried(name, Shop.sell(name, npc, items))
    :ok
  end

  @doc "Sells to somebody further away than that, across the sea if need be, when it is worth it."
  def sell_far(name, gear, within) do
    me = Body.look_in_bags(name)

    with true <- me["gold"] + me["bank"] >= @passage,
         {npc, items} <- name |> for_sale(gear) |> Loot.far(within),
         Logger.info("[players] #{name} goes to #{npc} to sell #{Enum.join(items, ", ")}"),
         # Others live there, too.
         :ok <- tried(name, Shop.sell(name, npc, items)),
         do: sell_loot(name, gear, within)

    :ok
  end

  # What nobody near enough buys is only a burden: down with it, the least worth first.
  defp lighten(name, gear) do
    me = Body.look_in_bags(name)

    if me["cap"] < @room and throw_least(name, me, gear, "for its weight"), do: lighten(name, gear)
  end

  @doc """
  A free slot for something it cannot do without, for the least worth of its loot if need
  be, but none of `kept`.
  """
  def make_room(name, kept \\ []) do
    me = Tidy.tidy(name)
    if Tidy.full?(me), do: throw_least(name, me, me["worn"] ++ kept, "to make room")
    :ok
  end

  # Answers whether it is gone.
  defp throw_least(name, me, gear, why) do
    worth = fn thing -> Enum.max([0 | Enum.map(thing.buyers, &(&1.price * thing.count))]) end

    with [_ | _] = things <- for_sale(name, gear) do
      %{item: item} = Enum.min_by(things, worth)
      Logger.info("[players] #{name} throws away #{item}, #{why}")
      Acts.count(Tidy.throw_away(name, Enum.filter(me["carried"], &(&1.name == item))), item) == 0
    else
      [] -> false
    end
  end

  defp for_sale(name, gear) do
    me = Body.see(name)
    here = Spot.at(me["pos"])
    for item <- loot(me, gear), do: %{item: item, count: Acts.count(me, item), buyers: Guide.buyers(item, here)}
  end

  # Of earlier hunts, too.
  # The wand is in the bag while there is no mana for it.
  defp loot(me, gear) do
    gear = gear ++ me["worn"] ++ if(Club.held?(me), do: Club.wands(me), else: [])
    gear = gear ++ Spear.kept(me)
    # Nor a bag, with whatever is in it.
    for %{name: item} = one <- me["carried"],
        item not in gear,
        not keep?(item),
        not is_map_key(one, :free),
        not is_map_key(one, :holds),
        uniq: true,
        do: item
  end

  defp keep?("empty" <> _), do: false
  defp keep?(item), do: item =~ ~r/coin|token|potion|rope|shovel|pick|machete|arrow|bolt|^(meat|ham)$/

  # What is left in the bag by then nobody here buys, and without potions it does not get far.
  defp buy_potions(name, potion) do
    if Acts.count(Body.look_in_bags(name), potion) == 0, do: make_room(name)
    buy(name, potion, potions(Body.see(name)))
  end

  # From the nearest merchant that can be reached.
  defp buy(name, item, amount) do
    me = Body.look_in_bags(name)
    me = if Tidy.untidy?(me), do: Tidy.tidy(name), else: me
    # The boat to a merchant far away costs more than somebody poor has left.
    within = if me["gold"] + me["bank"] < @well_off, do: 150, else: 400
    no_place? = Tidy.full?(me) and Acts.count(me, item) == 0

    sellers = if no_place?, do: [], else: Guide.sellers(item, Spot.at(me["pos"]))

    sellers
    |> Enum.filter(&(&1.distance < within))
    |> Enum.take(3)
    |> Enum.any?(fn %{npc: npc, price: price} ->
      me = Body.see(name)
      before = Acts.count(me, item)
      count = min(amount - before, div(me["gold"] + me["bank"], price))
      if count > 0, do: tried(name, Shop.buy(name, npc, item, count))
      count <= 0 or Acts.count(Body.look_in_bags(name), item) > before
    end)
  end

  defp drink(_, 0), do: :ok

  defp drink(name, left) do
    me = Body.see(name)

    if me["hp"] < me["maxHp"] * 0.6 and match?({:ok, _}, Acts.drink(name, "health potion")) do
      Process.sleep(1_500)
      drink(name, left - 1)
    end
  end

  defp recover(hunt, patience) do
    me = Body.see(hunt.name)
    hunt = recovering(hunt, me)

    if me["hp"] < me["maxHp"] * 0.6 and Clock.now() < patience and !starving?(hunt) do
      Process.sleep(2_000)
      recover(hunt, patience)
    end
  end
end
