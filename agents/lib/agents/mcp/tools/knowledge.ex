defmodule Agents.Mcp.Tools.Knowledge do
  @moduledoc "What is known of the whole world: places, ways, monsters and items."
  import Agents.Mcp.{Hands, Play, Schema}
  alias Agents.{Acts, Facts, Guide, Spot}
  alias Atlas.Lore

  def all do
    look = [read_only: true]

    [
      tool(
        "find_place",
        "Finds NPCs, towns and monster spawns by name, nearest first, with coordinates and directions.",
        [query: text(minLength: 2), limit: default(whole(minimum: 1, maximum: 30), 8)],
        look,
        &find_place/2
      ),
      tool(
        "plan_route",
        "Plans a trip without walking it: steps, boat fares, tools needed and the dangerous monsters living along the way.",
        place() ++ [town: optional(text()), npc: optional(text())],
        look,
        &plan_route/2
      ),
      tool(
        "monster_info",
        "Health, experience, damage, elemental weaknesses, loot and nearest spawns of a monster.",
        [name: text()],
        look,
        &monster_info/2
      ),
      tool(
        "read_wiki",
        "Searches a copy of TibiaWiki: quests step by step, places, hunting grounds, creatures, items, spells, NPCs and lore. Search in English with official names. What this server says (monster_info, item_info, find_place) wins over the wiki.",
        [query: text(minLength: 2, maxLength: 120), limit: default(whole(minimum: 1, maximum: 12), 6)],
        look,
        &read_wiki/2
      ),
      tool(
        "item_info",
        "Where to buy and sell an item, what drops it, and prices.",
        [item: item()],
        look,
        &item_info/2
      ),
      tool(
        "suggest_hunts",
        "Hunting spots that suit the character's level, reachable from here, with expected experience and threats.",
        [max_distance: default(whole(), 400), limit: default(whole(minimum: 1, maximum: 12), 6)],
        look,
        &suggest_hunts/2
      )
    ]
  end

  defp lore, do: Atlas.shared().lore
  defp here(play), do: Spot.at(me(play)["pos"])

  # ---- places

  defp find_place(play, %{query: query, limit: limit}) do
    atlas = Atlas.shared()
    here = here(play)
    wanted = String.downcase(query)
    say = &[at: Spot.json(&1), where: Guide.describe(&1), distance: Atlas.apart(here, &1)]

    npcs =
      cond do
        wanted =~ ~r/\A(bank|banker)s?\z/ -> with_role("banker", here)
        wanted =~ ~r/\A(boat|ship|sailor|captain)s?\z/ -> with_role("sailor", here)
        true -> Guide.people(query, here)
      end

    species =
      atlas.names
      |> Tuple.to_list()
      |> Enum.filter(&String.contains?(String.downcase(&1), wanted))
      |> Enum.sort_by(&String.length/1)
      |> Enum.take(3)

    [
      towns:
        for(
          %{name: name} = town <- atlas.towns,
          String.downcase(name) =~ wanted,
          do: [{:name, name} | say.(town.temple)]
        ),
      npcs:
        for %{name: name, at: at} <- Enum.take(npcs, limit) do
          npc = Lore.npc(atlas.lore, name)
          sells = npc && for(%{buy: price, name: ware} <- npc.shop, price not in [nil, 0], do: ware)
          [{:name, name} | say.(at)] ++ [role: npc[:role], sells: sells && Enum.take(sells, 8)]
        end,
      monsters:
        for name <- species do
          spots = name |> Guide.grounds(here) |> Enum.take(min(limit, 5))
          [name: name, spots: for(spot <- spots, do: say.(spot.at) ++ [spawns: spot.count, alsoThere: spot.others])]
        end
    ]
  end

  @doc "Those who are bankers, sailors or the like, nearest first."
  def with_role(role, here) do
    for({name, %{role: ^role}} <- lore().npcs, %{name: ^name} = npc <- Guide.people(name, here), do: npc)
    |> Enum.sort_by(& &1.distance)
  end

  defp plan_route(play, arguments) do
    me = me(play)
    here = Spot.at(me["pos"])

    goal =
      spot(arguments) || (arguments[:town] && Atlas.town(Atlas.shared(), arguments.town)[:temple]) ||
        (arguments[:npc] && List.first(Guide.people(arguments.npc, here))[:at]) ||
        refuse("say where to: x, y, z, a town or an npc")

    case Guide.route(here, goal, reach: 2, gold: 1_000_000) do
      nil ->
        [possible: false, reason: "no known way: quest doors, houses and level doors are not crossed"]

      route ->
        links = for %{link: link} <- route.legs, link != nil, do: link

        [
          possible: true,
          steps: route.steps,
          estimatedSeconds: round(route.steps * 0.35),
          boats: route.boats,
          questsNeeded: for(%{quest: quest} <- links, quest != nil, uniq: true, do: quest),
          fares: route.fares,
          yourGold: me["gold"],
          tools: for(%{kind: kind} <- links, kind in [:rope, :shovel], uniq: true, do: kind),
          strongestMonstersNearby: dangers(route.path),
          destination: Guide.describe(goal)
        ]
    end
  end

  defp dangers(path) do
    names = for at <- Enum.take_every(path, 8), {name, _} <- Guide.spawns(at, 6), uniq: true, do: name

    for(
      name <- names,
      exp = Guide.threat(name),
      exp > 0,
      do: [name: name, exp: exp, maxHit: Lore.monster(lore(), name).max_hit || 0]
    )
    |> Enum.sort_by(& &1[:exp], :desc)
    |> Enum.take(6)
  end

  # ---- the wiki

  defp read_wiki(play, %{query: query, limit: limit}) do
    passages = Guide.wiki(query, limit)
    if passages == [], do: refuse("the wiki has nothing about that: try other words, in English")

    [
      passages: for(one <- passages, do: [title: one.title, section: one.section, text: one.text]),
      onThisServer: Facts.about([query | Enum.map(passages, & &1.title)], here(play)),
      source: "TibiaWiki (tibia.fandom.com), CC BY-SA"
    ]
  end

  # ---- monsters and items

  defp monster_info(play, %{name: name}) do
    wanted = String.downcase(name)

    monster =
      Lore.monster(lore(), wanted) || Enum.find(Guide.monsters(), &String.contains?(String.downcase(&1.name), wanted)) ||
        refuse(~s(no monster is called "#{name}"))

    loot = monster.loot |> Enum.sort_by(& &1.chance, :desc) |> Enum.take(20)
    grounds = monster.name |> Guide.grounds(here(play)) |> Enum.take(4)

    [
      name: monster.name,
      hp: monster.hp,
      exp: monster.exp,
      speed: monster.speed,
      armor: monster.armor,
      defense: monster.defense,
      hostile: monster.hostile,
      boss: monster.boss,
      maxHit: monster.max_hit,
      class: monster.class,
      elements: if(monster.elements != %{}, do: Facts.elements(monster), else: %{}),
      loot: for(one <- loot, do: [item: one.name, chancePercent: one.chance / 1000, max: one.max]),
      note: "positive element percentages mean resistance, negative mean weakness",
      nearest:
        for(
          spot <- grounds,
          do: [at: Spot.json(spot.at), where: Guide.describe(spot.at), spawns: spot.count, distance: spot.distance]
        )
    ]
  end

  defp item_info(play, %{item: item}) do
    me = me(play)
    lore = lore()
    ids = if item == "", do: [], else: Guide.item_ids(item)
    if ids == [], do: refuse(~s(no item is called "#{item}"))
    id = Enum.find(ids, hd(ids), &(Lore.sellers(lore, &1) != [] or Lore.buyers(lore, &1) != []))
    drops = lore |> Lore.dropped_by(id) |> Enum.take(8)

    [
      id: id,
      name: Lore.item_name(lore, id),
      carried: Acts.count(me, id),
      soldBy: lore |> Lore.sellers(id) |> locate(me),
      boughtBy: lore |> Lore.buyers(id) |> locate(me),
      droppedBy: for(drop <- drops, do: [monster: drop.monster, chance: drop.chance, exp: drop.exp]),
      alternatives:
        if(length(ids) > 1, do: for(other <- Enum.take(ids, 10), do: [id: other, name: Lore.item_name(lore, other)]))
    ]
  end

  defp locate(traders, me) do
    here = Spot.at(me["pos"])

    for(
      %{npc: npc, price: price} <- traders,
      spot = Enum.find(Guide.people(npc, here), &(&1.name == npc)),
      do: [npc: npc, price: price, at: Spot.json(spot.at), distance: spot.distance, where: Guide.describe(spot.at)]
    )
    |> Enum.sort_by(& &1[:distance])
    |> Enum.take(6)
  end

  # ---- where to hunt

  defp suggest_hunts(play, %{max_distance: furthest, limit: limit}) do
    me = me(play)
    here = Spot.at(me["pos"])
    ceiling = max(12, me["level"] * 3.2)

    ways = [
      reach: 3,
      gold: me["gold"] + me["bank"],
      closed: me["closed"],
      rope: carries_one?(me, ropes()),
      shovel: carries_one?(me, shovels()),
      limit: 600_000
    ]

    spots =
      for(
        monster <- Guide.monsters(),
        suits?(monster, me, ceiling),
        ground <- monster.name |> Guide.grounds(here) |> Enum.take(6),
        ground.distance <= furthest and ground.count >= 3,
        do: rated(monster, ground, ceiling)
      )
      |> Enum.sort_by(& &1.score, :desc)
      |> reachable(here, ways, limit, [])

    [level: me["level"], spots: spots, hint: ~s(start_routine with name "hunt" and the "at" of a spot to grind it)]
  end

  defp suits?(monster, me, ceiling) do
    monster.hostile and !monster.boss and monster.exp > 0 and monster.exp <= ceiling and monster.exp >= ceiling / 25 and
      monster.hp <= me["maxHp"] * 1.6 and monster.max_hit <= me["maxHp"] * 0.45
  end

  defp rated(monster, ground, ceiling) do
    worst = ground.others |> Map.keys() |> Enum.map(&Guide.threat/1) |> Enum.max(fn -> 0 end)
    score = monster.exp * min(ground.count, 15) / (1 + ground.distance / 120) / if(worst > ceiling, do: 6, else: 1)
    %{monster: monster, ground: ground, worse?: worst > ceiling, score: score}
  end

  # One place for each kind of monster.
  defp reachable(spots, _, _, limit, found) when spots == [] or length(found) == limit, do: Enum.reverse(found)

  defp reachable([%{monster: monster, ground: ground} = spot | rest], here, ways, limit, found) do
    known? = Enum.any?(found, &(&1[:monster] == monster.name))

    case !known? && Guide.route(here, ground.at, ways) do
      %{} = route ->
        told = [
          monster: monster.name,
          exp: monster.exp,
          health: monster.hp,
          maxHit: monster.max_hit,
          spawns: ground.count,
          at: Spot.json(ground.at),
          where: Guide.describe(ground.at),
          steps: route.steps,
          fares: route.fares,
          alsoThere: ground.others,
          warning: if(spot.worse?, do: "something much stronger lives there")
        ]

        reachable(rest, here, ways, limit, [told | found])

      _ ->
        reachable(rest, here, ways, limit, found)
    end
  end
end
