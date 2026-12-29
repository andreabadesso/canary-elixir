defmodule Agents.Guide do
  @moduledoc """
  What the characters know of the world that does not change: ways, places, monsters,
  shops. Everything they ask of the atlas goes through here.
  """
  use GenServer
  alias Agents.{Arms, Clock, Spot}
  alias Atlas.Lore

  # Most ways are found within so many tiles, in a few milliseconds. The others take
  # up to seconds of a processor that the game needs too: only two of them at a time.
  @quick 20_000

  # Of the monsters that live together, so many come at once. So long somebody has to last
  # among them where it hunts, and so long where it only passes, in seconds.
  @pack 3
  @lasting 9
  @passing 5
  # How far apart to look at a way, and how far around it.
  @stride 6
  @beside 5
  @long_searches 2
  # How many steps somebody goes back to let another one pass.
  @aside 25

  def start_link(options), do: GenServer.start_link(__MODULE__, options, name: __MODULE__)

  # ---- ways

  @ropes [3003, 646, 9594, 9596, 9598]
  @shovels [3457, 5710, 9594, 9596, 9598]

  @doc "The rope or the shovel somebody carries, or nil."
  def tool(me, :rope), do: carried(me, @ropes)
  def tool(me, :shovel), do: carried(me, @shovels)
  defp carried(me, ids), do: Enum.find(ids, fn id -> Enum.any?(me["carried"], &(&1.id == id)) end)

  @doc "What decides which ways are open to somebody, as options for `route/3`."
  def means(me) do
    [
      gold: me["gold"] + me["bank"],
      rope: tool(me, :rope) != nil,
      shovel: tool(me, :shovel) != nil,
      closed: me["closed"]
    ]
  end

  @doc "The way as `Atlas.route/4` tells it, or nil. The search runs in the process that asks."
  def route(from, goal, options \\ []) do
    limit = Keyword.get(options, :limit, 3_000_000)
    atlas = Atlas.shared()

    with nil <- Atlas.route(atlas, from, goal, Keyword.put(options, :limit, min(limit, @quick))),
         true <- limit > @quick || nil do
      GenServer.call(__MODULE__, :take, :infinity)
      priority = Process.flag(:priority, :low)

      try do
        Atlas.route(atlas, from, goal, Keyword.put(options, :limit, limit))
      after
        Process.flag(:priority, priority)
        GenServer.cast(__MODULE__, {:done, self()})
      end
    end
  end

  @doc "A short way, for which nobody searches half the world, or nil."
  def nearby(from, goal, options), do: route(from, goal, Keyword.put(options, :limit, @quick))

  @doc "The steps to where somebody else can get past, or nil: see `Agents.Aside.steps/4`."
  def aside(from, occupied), do: Agents.Aside.steps(Atlas.shared(), from, occupied, @aside)

  def door(place), do: Atlas.door_item(Atlas.shared(), place)

  # ---- places

  def describe(place), do: Atlas.describe(Atlas.shared(), place)

  @doc "Where the dead of a town wake up, or nil."
  def temple(town), do: Enum.find_value(Atlas.shared().towns, &(&1.name == town && &1.temple))

  @doc "A town by its name, however it is written: `%{name: _, temple: _}` or nil."
  def town(name), do: Atlas.town(Atlas.shared(), name)

  @doc "The boats that go to a town, see `Atlas.Link`."
  def landings(town), do: Atlas.landings(Atlas.shared(), town)

  @doc """
  The people with these words in their names, closest first, after whoever has exactly
  that name: Luna is not Galuna, even when Galuna is nearer.
  """
  def people(name, near) do
    Atlas.shared()
    |> Atlas.find_npcs(name, near, NaiveDateTime.to_date(Clock.local()))
    |> Enum.sort_by(&(not called?(&1.name, name)))
  end

  @doc "Whether that is the whole name, in any letters."
  def called?(name, wanted), do: String.downcase(name) == String.downcase(wanted)

  def grounds(monster, near), do: Atlas.hunting_grounds(Atlas.shared(), monster, near)
  def spawns(place, radius), do: Atlas.spawns_near(Atlas.shared(), place, radius)

  # ---- facts

  @doc "What TibiaWiki says, see `Atlas.Wiki.search/3`; nothing when the atlas came without it."
  def wiki(question, limit), do: Atlas.Wiki.search(copy(), question, limit)

  @doc "What it says about hunting places, see `Atlas.Wiki.hunts/1`."
  def hunting_places, do: Atlas.Wiki.hunts(copy())

  @doc "The article with one of these names and where its subject is, see `Atlas.Wiki.place/2`."
  def wiki_place(names), do: Atlas.Wiki.place(copy(), names)

  defp copy, do: :canary_agents |> Application.get_env(:atlas, "") |> Path.join("wiki.bin")

  @doc "A monster by its name in any letters, or nil."
  def monster(name), do: Lore.monster(lore(), String.downcase(name))

  def monsters, do: for(name <- lore().order, do: lore().monsters[name])
  def threat(monster), do: Lore.threat(lore(), monster)
  @doc "Whether it would fight back; who is not known is not trusted."
  def hostile?(monster), do: not match?(%{hostile: false}, Lore.monster(lore(), monster))

  @doc "Whether an element does it no harm at all."
  def immune?(monster, element) do
    match?(%{elements: %{^element => resisted}} when resisted >= 100, Lore.monster(lore(), monster))
  end

  @doc "The words of the spells of a vocation up to a level."
  def spells(vocation, level), do: lore() |> Lore.spells_for(vocation, level) |> Enum.map(& &1.words)

  def food?(id), do: Lore.food?(lore(), id)
  def spell?(text), do: Lore.spell?(lore(), text)

  def mana(words) do
    case Enum.find(lore().spells, &(&1.words == words)) do
      %{mana: mana} when mana != nil -> mana
      _ -> 20
    end
  end

  def item_ids(name), do: Lore.item_ids(lore(), name)

  @doc "Who sells an item to a player, closest first: `%{npc: _, price: _, distance: _}`."
  def sellers(item, near), do: traders(item, near, &Lore.sellers/2)
  @doc "Who buys an item from a player, closest first."
  def buyers(item, near), do: traders(item, near, &Lore.buyers/2)

  defp traders(item, near, who) do
    ids = item_ids(item)
    id = Enum.find(ids, List.first(ids), &(Lore.sellers(lore(), &1) != [] or Lore.buyers(lore(), &1) != []))

    for(
      %{npc: npc, price: price} <- if(id, do: who.(lore(), id), else: []),
      spot = Enum.find(people(npc, near), &(&1.name == npc)),
      do: %{npc: npc, price: price, distance: spot.distance}
    )
    |> Enum.sort_by(& &1.distance)
    |> Enum.take(6)
  end

  defp lore, do: Atlas.shared().lore

  # ---- monsters for somebody of this size, and where they live

  @doc """
  Hunting places that suit a character and that it can reach from where it stands, best
  first, one for each kind of monster that its weapon hurts: `%{monster: _, exp: _, at: _}`.
  Neither there nor on the way does it meet more than it can bear; without any such place
  the least dangerous one.
  """
  def hunts(me, most, furthest) do
    here = Spot.at(me["pos"])
    ceiling = max(12, me["level"] * 3.2)

    suits? = fn monster ->
      monster.hostile && !monster.boss && monster.exp > 0 && monster.exp <= ceiling && monster.exp >= ceiling / 25 &&
        monster.hp <= me["maxHp"] * 1.6 && monster.max_hit <= me["maxHp"] * 0.45 &&
        !Arms.useless?(me, monster.name)
    end

    {bearable, others} =
      for(
        monster <- monsters(),
        suits?.(monster),
        ground <- monster.name |> grounds(here) |> Enum.take(6),
        ground.distance <= furthest and ground.count >= 3,
        do:
          {score(monster, ground, ceiling), monster, ground.at,
           danger(Map.put(ground.others, monster.name, ground.count))}
      )
      |> Enum.split_with(&bearable?(me, elem(&1, 3), @lasting))

    means = [reach: 3, limit: 600_000] ++ means(me)
    safe? = fn route -> Enum.all?(along(route.path), &bearable?(me, danger(&1), @passing)) end

    best = Enum.sort_by(bearable, &(-elem(&1, 0)))

    # Somebody in the middle of a dangerous place has no harmless way to anywhere.
    with [] <- reachable(best, here, means, most, safe?, []),
         [] <- reachable(best, here, means, most, fn _ -> true end, []),
         do: (bearable ++ others) |> Enum.sort_by(&elem(&1, 3)) |> reachable(here, means, 1, fn _ -> true end, [])
  end

  @doc """
  The damage in a second of the worst that come at once, out of the monsters that live
  together, `%{name => how many}`.
  """
  def danger(monsters) do
    monsters
    |> Enum.flat_map(fn {name, count} -> List.duplicate(Lore.damage(lore(), name), min(count, @pack)) end)
    |> Enum.sort(:desc)
    |> Enum.take(@pack)
    |> Enum.sum()
  end

  defp bearable?(me, danger, seconds), do: danger * seconds <= me["maxHp"]

  # Who lives beside the way, at one place after the other.
  defp along(path) do
    for at <- Enum.take_every(path, @stride), do: at |> spawns(@beside) |> Enum.frequencies_by(&elem(&1, 0))
  end

  defp score(monster, ground, ceiling) do
    worst = ground.others |> Map.keys() |> Enum.map(&threat/1) |> Enum.max(fn -> 0 end)
    monster.exp * min(ground.count, 15) / (1 + ground.distance / 120) / if(worst > ceiling, do: 6, else: 1)
  end

  defp reachable(grounds, _, _, most, _, found) when grounds == [] or length(found) == most, do: Enum.reverse(found)

  defp reachable([{_, monster, at, _} | rest], here, options, most, safe?, found) do
    route = if not Enum.any?(found, &(&1.monster == monster.name)), do: route(here, at, options)

    if route && safe?.(route),
      do: reachable(rest, here, options, most, safe?, [%{monster: monster.name, exp: monster.exp, at: at} | found]),
      else: reachable(rest, here, options, most, safe?, found)
  end

  @doc "The dens around a place, in walking order."
  def tour(center, radius) do
    dens = for {name, at} <- spawns(center, radius), threat(name) > 0, do: at

    dens
    |> Enum.reduce([], fn at, apart ->
      if Enum.any?(apart, &(Spot.distance(&1, at) < 5)), do: apart, else: [at | apart]
    end)
    |> Enum.reverse()
    |> visit(center, radius, [])
  end

  defp visit(left, _, _, tour) when left == [] or length(tour) == 40, do: Enum.reverse(tour)

  defp visit(left, here, radius, tour) do
    next = Enum.min_by(left, &Spot.distance(&1, here))
    left = List.delete(left, next)

    # Same floor and close by, but behind a wall? Then it is another cave.
    case route(here, next, reach: 2, limit: 20_000) do
      %{steps: steps} when steps <= radius * 5 -> visit(left, next, radius, [next | tour])
      _ -> visit(left, here, radius, tour)
    end
  end

  # ---- turns for the long searches

  @impl true
  def init(options) do
    case options[:atlas] do
      nil -> :ok
      # In a process of its own: what is left over from reading goes away with it.
      directory -> Task.async(fn -> directory |> Atlas.load(colors: false) |> Atlas.share() end) |> Task.await(60_000)
    end

    {:ok, %{searching: %{}, waiting: :queue.new()}}
  end

  @impl true
  def handle_call(:take, from, state), do: {:noreply, next(%{state | waiting: :queue.in(from, state.waiting)})}

  @impl true
  def handle_cast({:done, pid}, state) do
    {ref, searching} = Map.pop(state.searching, pid)
    if ref, do: Process.demonitor(ref, [:flush])
    {:noreply, next(%{state | searching: searching})}
  end

  # Whoever was told to do something else in the middle of a search.
  @impl true
  def handle_info({:DOWN, _, :process, pid, _}, state),
    do: {:noreply, next(%{state | searching: Map.delete(state.searching, pid)})}

  def handle_info(_, state), do: {:noreply, state}

  defp next(state) when map_size(state.searching) == @long_searches, do: state

  defp next(state) do
    case :queue.out(state.waiting) do
      {{:value, {pid, _} = from}, waiting} ->
        GenServer.reply(from, :ok)
        next(%{state | waiting: waiting, searching: Map.put(state.searching, pid, Process.monitor(pid))})

      {:empty, _} ->
        state
    end
  end
end
