defmodule Agents.Hunting.Company do
  @moduledoc """
  A party in the live world: gathers what its members see into one scene, asks the brain
  and says what everybody has to do. The leader may be a person, whom the others follow
  and protect, or a character that the brain leads as well.

  Nothing happens in here: `see/3` takes the news of a member, `look/2` answers with what
  to do now, and `Agents.Hunting.Party` does it. What there is to do:

    * `{:order, name, op, args}` - an order nobody waits for
    * `{:walk, name, place or :leader, options, ref}` and `{:halt, name}`; the end of a
      walk comes back through `arrived/4`
    * `{:mind, name, :brain | :reflexes}` - who heals and drinks from now on
    * `{:regroup, name}` - brings it to the leader at once
    * `{:supply, name, items}` and `{:give, name, items}`
    * `{:say, name, text, to}` - aloud, or in private to somebody
    * `{:plan, question}` and `{:discuss, question}` - for the model
    * `{:lever, name, args}` - pulls a lever, for `pulled/3`
    * `{:stranded, name}` - the hunt cannot be reached on foot
    * `:agreed` and `:dismiss`
  """
  alias Agents.{Guide, Senses, Spot}
  alias Agents.Hunting.{Brain, Formation, Ground, Grounds, Roster, Strategist, Talks}
  import Ground, only: [gap: 2]

  # How far around the leader the brain knows the map.
  @radius 34
  # This close to the ground of the hunt, whoever is attacked fights before walking back.
  @edge 12
  @lost 7_000
  # Behind a door that only opens for the leader.
  @shut_out 2_000
  @supply_every 20_000
  # Whoever leads on autopilot carries little and is topped up often.
  @provision_every 6_000
  # After a way that failed for a passing reason, such as somebody standing in a corridor.
  @detour 5_000
  @retreats 8_000
  @directions %{{0, -1} => 0, {1, 0} => 1, {0, 1} => 2, {-1, 0} => 3}

  defstruct [
    # `%{id: _, name: _, role: _, level: _}`
    :leader,
    :brain,
    :strategist,
    # `%{any: params, hunts: %{monster => params}}`
    :tactics,
    :habits,
    # Where the leader was last known to be, with the floor, and when.
    :leader_at,
    :leader_seen_at,
    :center,
    :look,
    # Where a hunt led by the brain takes place, until which level, and since when.
    :plot,
    # An exact place for some, held until the leader leaves.
    :rank,
    :unheard,
    :since,
    members: [],
    agreement: %{},
    # Companions stay where they are until told to come.
    holding: false,
    fixed: false,
    detour_until: nil,
    answering: false,
    talk: [],
    sight: [],
    last_words: nil,
    looked_at: nil,
    stats: %{fighting: 0, orders: 0, deaths: 0, lowest: 100, exp: 0, prey: %{}}
  ]

  @member %{me: nil, fresh: true, strayed: nil, walk: nil, mind: nil}

  @doc "`thinks` is whether a model may be asked for plans."
  def new(leader, tactics, agreement, now, thinks \\ true) do
    nowhere = Ground.new(0, 0, 0, 1, 1, fn _, _ -> {false, true} end)

    %__MODULE__{
      leader: leader,
      tactics: tactics,
      habits: tactics.any,
      brain: Brain.new(nowhere, [], &Grounds.breed/1, tactics.any),
      strategist: if(thinks, do: %Strategist{}),
      since: now
    }
    |> agree(agreement)
  end

  # ---- who is in it

  def add(company, name, role, companion, me, now) do
    member =
      Map.merge(@member, %{name: name, role: role, companion: companion, supplied_at: now, exp: me["exp"], me: me})

    %{company | members: company.members ++ [member], look: nil}
  end

  # No more orders for them, not even from the last look.
  def release(company, name), do: %{company | members: Enum.reject(company.members, &(&1.name == name)), look: nil}

  def member(company, name), do: Enum.find(company.members, &(&1.name == name))
  def companions(company), do: Enum.filter(company.members, & &1.companion)

  @doc "What the world says about a member now, nil when it is gone."
  def see(company, name, me), do: change(company, name, &%{&1 | me: me, fresh: true})

  defp change(company, name, how),
    do: %{company | members: Enum.map(company.members, &if(&1.name == name, do: how.(&1), else: &1))}

  @doc "The leader, as the world says when nobody of the party sees them."
  def locate(company, at, now), do: %{company | leader_at: at, leader_seen_at: now}

  def fell(company), do: update_in(company.stats.deaths, &(&1 + 1))

  # ---- the hunt on autopilot

  @doc "The brain leads as well: the leader's own character, `me`, hunts at a place `Grounds.survey/2` has seen."
  def drive(company, me, hunt, until_level, now) do
    company = %{company | leader: %{company.leader | id: me["id"]}, holding: false}
    company = company |> release(company.leader.name) |> add(company.leader.name, company.leader.role, false, me, now)
    plot = Map.merge(hunt, %{until_level: until_level, since: now, from: %{exp: me["exp"], level: me["level"]}})
    # Whoever leads comes first, as the one whose hunt it is.
    %{company | members: Enum.sort_by(company.members, & &1.companion), plot: plot}
  end

  @doc "Gives the character back to whoever plays it: `{acts, company}`."
  def hand_over(company) do
    name = company.leader.name
    acts = if company.plot && member(company, name), do: [{:halt, name}, {:mind, name, :reflexes}], else: []
    company = unsettle(%{company | plot: nil})
    {acts, if(acts != [], do: release(company, name), else: company)}
  end

  defp settle(company, ground, dens), do: %{company | brain: Brain.settle(company.brain, ground, dens)}
  defp unsettle(company), do: %{company | fixed: false, center: nil}

  # On the way to the hunt, or already there and on known ground.
  defp steer(%{plot: nil} = company, _), do: {[], company}

  defp steer(company, now) do
    case Enum.find(company.members, &(not &1.companion)) do
      %{me: me} = member when me != nil -> steer(company, member, company.plot, now)
      _ -> {[], company}
    end
  end

  defp steer(company, %{me: me} = member, plot, now) do
    {x, y, z} = at = Spot.at(me["pos"])

    cond do
      z == plot.ground.z and Ground.steps(plot.ground, {x, y}, flat(plot.at)) != :infinity ->
        {halt, company} = stop_walking(company, member)
        company = if company.fixed, do: company, else: %{settle(company, plot.ground, plot.dens) | fixed: true}
        {give, company} = provision(company, member, now)
        {halt ++ give, company}

      # Chased over the edge of the hunt: a walker does not fight back, so first things
      # first, on the ground around here.
      besieged?(me, at, plot.ground) ->
        {halt, company} = stop_walking(company, member)
        {halt, if(company.fixed, do: unsettle(company), else: company)}

      member.walk == nil and (company.detour_until == nil or now >= company.detour_until) ->
        company = if company.fixed, do: unsettle(company), else: company
        set_off(company, member, plot.at, reach: 1, timeout: 600_000)

      true ->
        {[], company}
    end
  end

  # Just outside the hunt, with something hostile close by.
  defp besieged?(me, {x, y, z}, ground) do
    %{x0: x0, y0: y0, width: width, height: height} = ground
    beyond = Enum.max([x0 - x, x - (x0 + width - 1), y0 - y, y - (y0 + height - 1), 0])
    z == ground.z and beyond <= @edge and Enum.any?(Senses.enemies(me), &(&1["distance"] <= 5))
  end

  # The companions share what they carry with whoever leads them.
  defp provision(company, %{me: me} = member, now) do
    if now - member.supplied_at > @provision_every and me["searched"] do
      company = change(company, member.name, &%{&1 | supplied_at: now})

      short =
        for item <- Roster.provisions(member.role, me["level"]),
            missing = item.count - carried(me, item.id),
            missing >= item.least,
            do: %{item | count: missing}

      {if(short != [], do: [{:give, member.name, short}], else: []), company}
    else
      {[], company}
    end
  end

  defp carried(me, id), do: Enum.sum(for item <- me["carried"], item.id == id, do: item.count)

  # ---- walking by the map

  defp set_off(company, member, goal, options) do
    ref = make_ref()
    {[{:walk, member.name, goal, options, ref}], change(company, member.name, &%{&1 | walk: ref})}
  end

  defp stop_walking(company, %{walk: nil}), do: {[], company}
  defp stop_walking(company, member), do: {[{:halt, member.name}], change(company, member.name, &%{&1 | walk: nil})}

  @doc "A walk ended with `:ok` or `{:error, reason}`."
  def arrived(company, name, ref, result, now) do
    case member(company, name) do
      %{walk: ^ref} = member ->
        company = change(company, name, &%{&1 | walk: nil})

        case result do
          {:error, reason} when not member.companion and company.plot != nil ->
            # Asking the map again would get the same answer: a search of the whole world,
            # several times a second.
            acts = if reason == :no_way, do: [{:stranded, name}], else: []
            {acts, %{company | detour_until: now + @detour}}

          _ ->
            {[], company}
        end

      # Called off, not failed.
      _ ->
        {[], company}
    end
  end

  # Stairs, boats and long ways: beyond what the brain sees, walking is left to the map.
  defp follow(company, {lead, z}, now) do
    for %{companion: true, me: me} = member when me != nil <- company.members, reduce: {[], company} do
      {acts, company} ->
        duty = Map.get(company.agreement, member.role, %{})
        {x, y, floor} = Spot.at(me["pos"])
        away = if floor == z, do: gap({x, y}, lead), else: :infinity

        if company.holding or (duty[:post] == :hold and away <= 40) do
          {acts, company}
        else
          {supply, company} = resupply(company, member, now)
          {more, company} = catch_up(company, member(company, member.name), duty, {x, y}, away, lead, now)
          {acts ++ supply ++ more, company}
        end
    end
  end

  defp resupply(company, %{me: me} = member, now) do
    if now - member.supplied_at > @supply_every do
      items = Roster.supplies(member.role, me["level"])
      low = Enum.any?(items, &(not &1.quiver and carried(me, &1.id) < &1.count * 0.4))
      {if(low, do: [{:supply, member.name, items}], else: []), change(company, member.name, &%{&1 | supplied_at: now})}
    else
      {[], company}
    end
  end

  # Close by but behind a wall is as lost as far away. Numbers come before atoms: what is
  # on another floor is further than anything.
  defp catch_up(company, member, duty, at, away, lead, now) do
    ground = company.brain.ground
    steps = if away == :infinity, do: :infinity, else: Ground.steps(ground, at, lead)
    lost = away > if(duty[:pull], do: 18, else: 13) or (steps > 45 and away > 1)
    # Quest and level doors open for the leader alone: no way around, no use in looking for one.
    shut_out = lost and steps == :infinity and away <= 13 and Ground.steps(ground, lead, lead) == 0
    strayed = member.strayed || now

    cond do
      not lost ->
        # From here on the brain takes over: a walker does not fight back.
        stop_walking(change(company, member.name, &%{&1 | strayed: nil}), member)

      now - strayed > if(shut_out, do: @shut_out, else: @lost) or (away != :infinity and away > 60) ->
        # Too far to be of any use on foot: they catch up out of sight.
        {halt, company} = company |> change(member.name, &%{&1 | strayed: now}) |> stop_walking(member)
        {halt ++ [{:regroup, member.name}], company}

      member.walk == nil ->
        company
        |> change(member.name, &%{&1 | strayed: strayed})
        |> set_off(member, :leader, reach: 2, boats: false, timeout: @lost)

      true ->
        {[], change(company, member.name, &%{&1 | strayed: strayed})}
    end
  end

  # ---- what they see together

  # The leader's own character, or as seen by whoever has them on the screen, or as the
  # party tells: when they leave the world it has another leader, one of the companions.
  defp find_leader(company, now) do
    %{id: id, name: name} = company.leader
    here = for %{me: me} = member when me != nil <- company.members, do: member

    seen =
      case Enum.find(here, &(&1.name == name)) do
        %{me: me} ->
          me["pos"]

        nil ->
          Enum.find_value(here, &Senses.creature(&1.me, id)) || Enum.find_value(here, &led(&1.me["lead"], id))
      end

    if seen, do: company |> hurry(Spot.at(seen), now) |> locate(Spot.at(seen), now), else: company
  end

  # Nobody walks that far between two looks: it was a teleport or a boat, and looking for
  # the way on foot would leave the leader alone for as long as that takes.
  defp hurry(%{leader_at: {x, y, z}} = company, {to_x, to_y, to_z}, now) do
    if gap({x, y}, {to_x, to_y}) > if(z == to_z, do: 13, else: 3) and now - company.leader_seen_at < @lost,
      do: update_in(company.members, fn all -> Enum.map(all, &%{&1 | strayed: now - @lost - 1}) end),
      else: company
  end

  defp hurry(company, _, _), do: company

  defp led(%{"id" => id} = lead, id), do: lead
  defp led(_, _), do: nil

  # Everything the party sees, on the leader's floor: `{scene, names of those who see it}`.
  defp scene(company, z) do
    here = for %{me: me} = member when me != nil <- company.members, me["pos"]["z"] == z, do: member
    present = Enum.filter(here, &(&1.walk == nil and &1.me["hp"] > 0))
    own = MapSet.new(for %{me: me} when me != nil <- company.members, do: me["id"])

    seen =
      for %{me: me} <- present,
          hostile = MapSet.new(Senses.enemies(me), & &1["id"]),
          one <- me["creatures"],
          one["z"] == z and one["id"] not in own,
          into: %{},
          do: {one["id"], sort_out(company, one, one["id"] in hostile)}

    kinds = Enum.group_by(Map.values(seen), &elem(&1, 0), &elem(&1, 1))
    # Whoever travels by the map is followed and healed like a person.
    traveller = for %{companion: false, walk: walk} = member when walk != nil <- here, do: %{unit(member) | guest: true}
    units = Enum.sort_by(Enum.map(present, &unit/1) ++ traveller ++ Map.get(kinds, :guest, []), & &1.id)

    scene = %{units: units, foes: Enum.sort_by(Map.get(kinds, :foe, []), & &1.id), others: Map.get(kinds, :other, [])}
    {scene, MapSet.new(present, & &1.name)}
  end

  defp sort_out(company, one, hostile) do
    at = {one["x"], one["y"]}

    cond do
      hostile ->
        {:foe, %{id: one["id"], name: one["name"], at: at, hp: one["hp"] || 100, prey: one["prey"]}}

      one["kind"] == "player" and (one["id"] == company.leader.id or one["party"] == true) ->
        {:guest, guest(company, one, at)}

      true ->
        {:other, at}
    end
  end

  defp unit(%{role: role, me: me}) do
    build = Roster.recruit(role, me["level"])
    hasted = "hasted" in me["conditions"]

    %{
      id: me["id"],
      role: role,
      level: me["level"],
      magic: me["magic"],
      skill: build.skill,
      attack: build.attack,
      speed: if(hasted, do: build.speed, else: me["speed"] || build.speed),
      at: flat(Spot.at(me["pos"])),
      hp: me["hp"],
      max_hp: me["maxHp"],
      mana: me["mana"],
      max_mana: me["maxMana"],
      shield: "mana_shield" in me["conditions"],
      hasted: hasted,
      target: me["target"],
      bag:
        Enum.reduce(me["carried"], %{}, fn item, bag -> Map.update(bag, item.name, item.count, &(&1 + item.count)) end),
      guest: false
    }
  end

  # Somebody the brain does not move: only what the eyes tell is known.
  defp guest(company, one, at) do
    leader = company.leader
    role = if one["id"] == leader.id, do: leader.role, else: Roster.role(one["vocation"] || "") || :knight
    build = Roster.recruit(role, one["level"] || leader.level)

    Map.merge(build, %{
      id: one["id"],
      at: at,
      hp: (one["hp"] || 100) * build.hp / 100,
      max_hp: build.hp,
      max_mana: build.mana,
      shield: false,
      hasted: true,
      target: nil,
      bag: %{},
      guest: true
    })
  end

  # ---- every moment

  @doc "What to do now: `{acts, company}`."
  def look(company, now) do
    passed = if company.looked_at, do: min(1_000, now - company.looked_at), else: 0
    company = %{company | looked_at: now} |> find_leader(now) |> count_experience()

    case company.leader_at do
      nil ->
        {[], company}

      {x, y, z} ->
        {steering, company} = steer(company, now)
        company = company |> break_ranks({x, y}, z) |> know_the_ground({x, y}, z)
        # The world tells what it sees less often than the brain is asked: old news are
        # not read twice.
        news = company.look == nil or company.look.z != z or Enum.any?(company.members, & &1.fresh)
        company = if news, do: read_news(company, z), else: company
        {following, company} = if news, do: follow(company, {{x, y}, z}, now), else: {[], company}
        {minds, company} = set_minds(company)
        {deciding, company} = decide(company, news, passed, now)
        {steering ++ following ++ minds ++ deciding, company}
    end
  end

  defp count_experience(company) do
    gained =
      case company.members do
        [%{me: %{"exp" => exp}, exp: before} | _] when is_number(before) -> max(0, exp - before)
        _ -> 0
      end

    members = Enum.map(company.members, &%{&1 | exp: if(&1.me, do: &1.me["exp"], else: &1.exp)})
    update_in(%{company | members: members}.stats.exp, &(&1 + gained))
  end

  defp break_ranks(%{rank: nil} = company, _, _), do: company

  defp break_ranks(%{rank: rank} = company, lead, z) do
    if z != rank.z or gap(rank.at, lead) > if(rank.rite, do: 7, else: 4),
      do: %{agree(company, lasting(company)) | rank: nil},
      else: company
  end

  defp know_the_ground(%{fixed: true} = company, _, _), do: company

  defp know_the_ground(%{center: center} = company, lead, z) do
    if center != nil and elem(center, 1) == z and gap(elem(center, 0), lead) <= @radius - 18 do
      company
    else
      # Whoever was told to stay somewhere on another floor comes along.
      company =
        if center != nil and elem(center, 1) != z, do: agree(company, Talks.release(company.agreement)), else: company

      {x, y} = lead
      {ground, dens} = Grounds.around({x, y, z}, @radius)
      %{settle(company, ground, dens) | center: {lead, z}}
    end
  end

  defp read_news(company, z) do
    {scene, present} = scene(company, z)

    %{
      company
      | look: %{scene: scene, present: present, z: z},
        members: Enum.map(company.members, &%{&1 | fresh: false}),
        sight: scene.foes |> Enum.map(& &1.name) |> Enum.uniq()
    }
  end

  # The brain heals, drinks and picks targets: two minds would waste each other's
  # cooldowns. It says so again every time, for those it really looks after: whoever is
  # elsewhere or travels by the map lives by its own reflexes.
  defp set_minds(company) do
    minded = fn member -> member.walk == nil and member.name in company.look.present end

    acts =
      for member <- company.members, minded.(member) or member.mind == :brain do
        {:mind, member.name, if(minded.(member), do: :brain, else: :reflexes)}
      end

    {acts, %{company | members: Enum.map(company.members, &%{&1 | mind: if(minded.(&1), do: :brain, else: :reflexes)})}}
  end

  defp decide(%{look: %{scene: %{units: []}}} = company, _, _, _), do: {[], company}

  defp decide(company, news, passed, now) do
    scene = Map.put(company.look.scene, :now, now)
    company = if news, do: adapt(company, scene.foes), else: company
    company = put_in(company.brain.params, Strategist.bend(company.habits, stance(company)))
    {asking, company} = consider(company, scene)
    {orders, brain} = Brain.think(company.brain, scene, news)
    company = %{company | brain: brain} |> count(scene, orders, passed)

    present =
      for %{name: name, me: me} = member when me != nil <- company.members, name in company.look.present, do: member

    acts =
      for order <- orders,
          member = Enum.find(present, &(&1.me["id"] == order.by)),
          act <- carry_out(company, member, order, scene),
          do: act

    {asking ++ acts, company}
  end

  defp stance(%{strategist: nil}), do: :normal
  defp stance(%{strategist: strategist}), do: strategist.plan.stance

  defp consider(%{strategist: nil} = company, _), do: {[], company}

  defp consider(company, scene) do
    with %{} = lead <- Enum.find(scene.units, &(&1.id == company.leader.id)) do
      {question, strategist, brain} = Strategist.consider(company.strategist, company.brain, scene, lead)
      {if(question, do: [{:plan, question}], else: []), %{company | strategist: strategist, brain: brain}}
    else
      nil -> {[], company}
    end
  end

  @doc "What the model said to `{:plan, question}`."
  def planned(company, answer, {_, _, around}, now) do
    {warning, strategist, brain} = Strategist.decide(company.strategist, company.brain, answer, around, now)
    company = %{company | strategist: strategist, brain: brain}
    {if(warning, do: say(company, warning), else: []), company}
  end

  # Habits trained for what is in front of the party, or the general ones.
  defp adapt(company, []), do: company

  defp adapt(company, foes) do
    {main, _} =
      foes
      |> Enum.map(&String.downcase(&1.name))
      |> Enum.reduce([], fn name, count -> List.keystore(count, name, 0, {name, worth(count, name)}) end)
      |> Enum.max_by(&elem(&1, 1))

    company = %{company | habits: Map.get(company.tactics.hunts, main, company.tactics.any)}
    update_in(company.stats.prey, &Map.update(&1, main, 1, fn times -> times + 1 end))
  end

  defp worth(count, name) do
    {_, sum} = List.keyfind(count, name, 0, {name, 0})
    sum + 1 + (Grounds.breed(name) || %{exp: 0}).exp
  end

  defp count(company, scene, orders, passed) do
    stats = %{company.stats | orders: company.stats.orders + length(orders)}

    stats =
      if company.brain.mood == :fight do
        lowest =
          for unit <- scene.units,
              not unit.guest,
              reduce: stats.lowest,
              do: (low -> min(low, 100 * unit.hp / unit.max_hp))

        %{stats | lowest: lowest, fighting: stats.fighting + passed}
      else
        stats
      end

    %{company | stats: stats}
  end

  # ---- orders for the world

  defp carry_out(%{holding: true}, %{companion: true}, %{do: :walk}, _), do: []

  defp carry_out(_, member, %{do: :walk, path: path}, _) do
    here = flat(Spot.at(member.me["pos"]))

    case directions(here, if(hd(path) == here, do: tl(path), else: path)) do
      [] -> []
      steps -> [{:order, member.name, "walk", %{dirs: steps}}]
    end
  end

  defp carry_out(_, member, %{do: :drink, item: item}, _),
    do: [{:order, member.name, "useOn", %{item: %{id: item_id(member.me, item)}, target: %{self: true}}}]

  # Nothing hostile leaves a protection zone.
  defp carry_out(_, %{me: %{"pz" => true}}, %{do: what}, _) when what != :cast, do: []
  defp carry_out(_, member, %{do: :attack, on: foe}, _), do: [{:order, member.name, "attack", %{creature: foe}}]

  defp carry_out(_, member, %{do: :rune, item: item} = order, _) do
    target =
      case order do
        %{on: foe} -> %{creature: foe}
        %{at: {x, y}} -> %{x: x, y: y, z: member.me["pos"]["z"]}
      end

    [{:order, member.name, "useOn", %{item: %{id: item_id(member.me, item)}, target: target}}]
  end

  defp carry_out(company, member, %{do: :cast, friend: friend, words: words}, _) do
    known = Enum.find(company.members, &(&1.me != nil and &1.me["id"] == friend))
    name = if known, do: known.name, else: Senses.creature(member.me, friend)["name"]
    if name, do: [{:order, member.name, "say", %{text: ~s(#{words} "#{name}")}}], else: []
  end

  defp carry_out(_, member, %{do: :cast, words: words} = order, scene) do
    foe = order[:on]
    turn = if order[:side], do: [{:order, member.name, "turn", %{dir: order.side}}], else: []

    aim =
      if foe && member.me["target"] != foe && Enum.any?(scene.foes, &(&1.id == foe)),
        do: [{:order, member.name, "attack", %{creature: foe}}],
        else: []

    turn ++ aim ++ [{:order, member.name, "say", %{text: words}}]
  end

  # A path as steps, up to the first tile that is not next to the one before.
  defp directions({x, y}, [{nx, ny} = next | path]) do
    case @directions[{nx - x, ny - y}] do
      nil -> []
      direction -> [direction | directions(next, path)]
    end
  end

  defp directions(_, []), do: []

  defp item_id(me, name) do
    case Enum.find(me["carried"], &(&1.name == name)) do
      %{id: id} -> id
      nil -> List.first(Guide.item_ids(name))
    end
  end

  defp flat({x, y, _}), do: {x, y}

  # ---- talking

  # One companion speaks for all, in letters that every game client shows.
  defp say(company, text, by \\ nil, privately \\ false) do
    by = by || Enum.find_value(company.members, &(&1.companion && &1.me && &1.name))
    plain = text |> String.normalize(:nfd) |> String.replace(~r/[^\x20-\x7e]/u, "")

    if by && plain != "" && not Guide.spell?(plain),
      do: [{:say, by, plain, if(privately, do: company.leader.name)}],
      else: []
  end

  defp agree(company, agreement), do: %{company | agreement: agreement, brain: %{company.brain | duties: agreement}}

  @doc """
  What a member heard, a happening of `Agents.Body`. What the leader says is understood by
  rule when it is plain, otherwise by the model, once.
  """
  def hear(company, name, %{type: type, from: from, text: text}, now) when type in [:heard, :private, :channel] do
    alone = if type == :private, do: name
    text = String.trim(text)
    # Everybody in earshot hears the same words: the first to do so deals with them.
    again = alone == nil and match?({^text, at} when now - at < 1_500, company.last_words)

    if from != company.leader.name or text == "" or String.starts_with?(text, ["!", "/"]) or again,
      do: {[], company},
      else: understand(if(alone, do: company, else: %{company | last_words: {text, now}}), text, alone, now)
  end

  def hear(company, _, _, _), do: {[], company}

  defp understand(company, text, alone, now) do
    with nil <- arrange(company, text, alone) do
      cond do
        plain = Talks.by_rule(text, Enum.map(companions(company), & &1.role)) ->
          settle_on(company, plain, text, alone, now)

        company.answering ->
          {[], %{company | unheard: {text, alone}}}

        true ->
          discuss(company, text, alone)
      end
    end
  end

  # `{:discuss, question}`: `system` and `prompt` for the model, and what the wiki has to
  # be told, too, if the answer wants something looked up.
  defp discuss(company, text, alone) do
    %{name: name, level: level, role: role} = company.leader
    to = if alone, do: member(company, alone)[:role]
    percent = fn part, whole -> floor(100 * part / max(1, whole) + 0.5) end

    present =
      for %{me: me} = one when me != nil <- companions(company) do
        "#{one.role} #{one.name} (vida #{percent.(me["hp"], me["maxHp"])}%, mana #{percent.(me["mana"], me["maxMana"])}%)"
      end

    nearby = company.brain.dens |> Enum.map(& &1.title) |> Enum.uniq() |> Enum.take(12)
    none = fn names -> if names == [], do: "nenhum", else: Enum.join(names, ", ") end

    prompt =
      [
        "Companheiros presentes: #{Enum.join(present, ", ")}.",
        "Líder: #{name}, #{role} nível #{level}.",
        "Monstros na tela: #{none.(company.sight)}. Monstros que nascem por perto: #{none.(nearby)}.",
        "Combinados atuais: #{Talks.summary(company.agreement)}.#{if company.holding, do: " O grupo está parado esperando."}",
        if(company.talk != [], do: "Conversa até aqui:\n#{Enum.join(company.talk, "\n")}"),
        "O líder disse#{if to, do: " em particular ao #{to}"}: #{JSON.encode!(String.slice(text, 0, 250))}"
      ]
      |> Enum.filter(& &1)
      |> Enum.join("\n")

    asker = %{name: name, level: level, vocation: role, pos: company.leader_at && Spot.json(company.leader_at)}
    question = %{system: Talks.system(), prompt: prompt, text: text, alone: alone, asker: asker, talk: company.talk}
    {[{:discuss, question}], %{company | answering: true}}
  end

  @doc "What the model said to `{:discuss, question}`, as `Agents.Hunting.Talks.read/1` tells it, or nil when nothing came."
  def answered(company, answer, question, now) do
    {acts, company} = if answer, do: settle_on(company, answer, question.text, question.alone, now), else: {[], company}
    {unheard, company} = {company.unheard, %{company | answering: false, unheard: nil}}

    with {text, alone} <- unheard do
      {more, company} = discuss(company, text, alone)
      {acts ++ more, company}
    else
      nil -> {acts, company}
    end
  end

  defp settle_on(company, answer, text, alone, now) do
    spots = for %{me: me} = one when me != nil <- company.members, into: %{}, do: {one.role, flat(Spot.at(me["pos"]))}
    company = agree(company, Talks.agree(company.agreement, answer, spots))
    moving = Enum.any?(answer.duties, &(&1.post not in [nil, :hold]))
    company = if moving, do: %{company | holding: false}, else: company
    {acts, company} = together(company, answer.everybody, now)

    if answer.everybody == :line and company.leader_at != nil do
      {more, company} = line(company, alone)
      {acts ++ more, company}
    else
      concerned =
        case answer.duties |> Enum.map(& &1.who) |> Enum.uniq() do
          [[role]] -> role
          _ -> nil
        end

      speaker = alone || speaker(company, concerned, answer.by)
      reply = if answer.reply != "", do: ["#{concerned || answer.by || "companheiro"}: #{answer.reply}"], else: []
      company = remember(company, ["líder: #{String.slice(text, 0, 160)}" | reply])
      last = if answer.everybody == :dismiss, do: :dismiss, else: :agreed
      {acts ++ say(company, answer.reply, speaker, alone != nil) ++ [last], company}
    end
  end

  # The person is back.
  defp together(company, :wait, _), do: hand_over(%{company | holding: true})
  defp together(company, :follow, _), do: {[], agree(%{company | holding: false}, Talks.release(company.agreement))}
  defp together(company, :retreat, now), do: {[], put_in(%{company | holding: false}.brain.retreat, now + @retreats)}
  defp together(company, _, _), do: {[], company}

  defp speaker(company, concerned, by) do
    by = by && String.downcase(by)
    present = Enum.filter(companions(company), & &1.me)

    called? = fn one ->
      by not in [nil, ""] and
        (by =~ Atom.to_string(one.role) or (one.role == :mage and by =~ "sorcerer") or
           String.contains?(String.downcase(one.name), by))
    end

    (Enum.find(present, &(&1.role == concerned)) || Enum.find(present, called?))[:name]
  end

  defp remember(company, lines), do: %{company | talk: Enum.take(company.talk ++ lines, -8)}

  # ---- exact places: a line, the marked tiles of a quest, behind somebody

  defp arrange(%{leader_at: nil}, _, _), do: nil

  defp arrange(company, text, alone) do
    others = standing(company)

    with wish when wish != nil <- Formation.placing(text, others),
         {acts, company} <- place(company, wish, others, alone) do
      {acts, remember(company, ["líder: #{String.slice(text, 0, 160)}"])}
    end
  end

  defp standing(company) do
    {_, _, z} = company.leader_at

    for %{me: me} = one when me != nil <- companions(company), {x, y, ^z} <- [Spot.at(me["pos"])] do
      %{id: me["id"], name: one.name, role: one.role, at: {x, y}}
    end
  end

  defp place(company, :line, _, alone), do: line(company, alone)
  defp place(%{rank: nil}, :lever, _, _), do: nil
  defp place(%{rank: %{rite: nil}}, :lever, _, _), do: nil

  defp place(%{rank: %{rite: rite}} = company, :lever, others, alone) do
    lead = flat(company.leader_at)
    hand = Enum.find(others, &(gap(&1.at, rite.lever) <= 1))
    taken = [lead | Enum.map(others, & &1.at)]
    missing = Enum.count(rite.tiles, &(&1 not in taken))

    cond do
      hand == nil and gap(lead, rite.lever) <= 1 ->
        {say(company, "So quem ta do lado da alavanca alcanca: e voce.", alone), company}

      hand == nil ->
        {say(company, "Ainda nao cheguei na alavanca.", alone), company}

      missing > 0 ->
        what = if lead in rite.tiles, do: "Ja vai.", else: "Pisa no quadrado vazio."
        {say(company, "Falta #{missing} no lugar. #{what}", hand.name), company}

      true ->
        {x, y} = rite.lever
        {[{:lever, hand.name, %{item: %{x: x, y: y, z: rite.z}}}], company}
    end
  end

  defp place(company, {:come, who}, _, _) do
    duty = company.agreement |> Map.get(who.role, %{}) |> Map.drop([:spot, :pull]) |> Map.put(:post, :near)
    company = agree(%{company | holding: false}, Map.put(company.agreement, who.role, duty))
    {say(company, "To indo.", who.name), company}
  end

  defp place(company, {:beside, who, whom}, others, _) do
    lead = flat(company.leader_at)
    taken = [lead | for(one <- others, one.id != who.id, do: one.at)]

    case Formation.behind(whom, lead, &(open?(company, &1) and &1 not in taken)) do
      nil ->
        {say(company, "Nao tem espaco atras de #{whom.name}.", who.name), company}

      spot ->
        company = stand(company, %{who.id => spot}, company.rank && company.rank.rite)
        {say(company, "Atras de #{whom.name}, pode deixar.", who.name), company}
    end
  end

  defp line(company, alone) do
    others = standing(company)
    lead = flat(company.leader_at)
    {rite, at} = Formation.line_up(%{at: company.leader_at}, others, &open?(company, &1))
    knight = Enum.any?(others, &(&1.role == :knight))

    words =
      cond do
        at == %{} ->
          "Nao tem espaco pra fila aqui."

        rite == nil ->
          "Em fila!"

        company.leader.level < rite.level ->
          "Precisa de level #{rite.level} aqui, voce ainda nao tem."

        lead == hd(rite.tiles) and knight ->
          "Quem fica na alavanca cai do lado dos demons. Vai pra outro quadrado e fala: em linha. Eu puxo."

        lead == hd(rite.tiles) ->
          "Em posicao! Puxa quando quiser."

        lead in rite.tiles ->
          "Em posicao! Fala: puxa, que eu puxo a alavanca."

        true ->
          "Em posicao! Pisa no quadrado vazio e fala: puxa."
      end

    company = if at == %{}, do: company, else: stand(company, at, rite || (company.rank && company.rank.rite))
    {say(company, words, alone), company}
  end

  # Holds until the leader leaves: nobody has to be told to come along afterwards.
  defp stand(company, at, rite) do
    {x, y, z} = company.leader_at
    before = lasting(company)

    agreement =
      for %{me: me} = one when me != nil <- company.members, spot = at[me["id"]], reduce: company.agreement do
        agreement ->
          duty = agreement |> Map.get(one.role, %{}) |> Map.delete(:pull) |> Map.merge(%{post: :hold, spot: spot})
          Map.put(agreement, one.role, duty)
      end

    spots = MapSet.new(Map.values(at) ++ if(company.rank, do: MapSet.to_list(company.rank.spots), else: []))
    {place, floor} = if rite, do: {Enum.at(rite.tiles, 1), rite.z}, else: {{x, y}, z}

    agree(
      %{company | holding: false, rank: %{at: place, z: floor, before: before, spots: spots, rite: rite}},
      agreement
    )
  end

  @doc "What stays agreed once everybody is free to leave their tile."
  def lasting(%{rank: nil} = company), do: company.agreement

  def lasting(%{rank: rank} = company) do
    Map.new(company.agreement, fn {role, duty} ->
      if duty[:spot] && duty.spot in rank.spots do
        before = Map.get(rank.before, role, %{})
        {role, duty |> Map.drop([:post, :spot, :pull]) |> Map.merge(Map.take(before, [:post, :spot, :pull]))}
      else
        {role, duty}
      end
    end)
  end

  defp open?(company, tile), do: Ground.steps(company.brain.ground, tile, tile) == 0

  @doc "What `{:lever, name, _}` led to: `{:ok, messages}` or `{:error, _}`."
  def pulled(company, name, {:ok, [heard | _]}), do: say(company, heard, name)
  def pulled(_, _, {:ok, []}), do: []
  def pulled(company, name, _), do: say(company, "A alavanca nao mexeu.", name)

  # ---- for spectators

  def report(company, now) do
    %{stats: stats, leader: leader, strategist: strategist} = company
    percent = fn part, whole -> floor(100 * part / max(1, whole) + 0.5) end
    tenths = fn ms -> floor(ms / 6_000 + 0.5) / 10 end
    {main, _} = Enum.max_by(stats.prey, &elem(&1, 1), fn -> {nil, 0} end)

    %{
      leader: leader.name,
      level: leader.level,
      members:
        for %{me: me} = one when me != nil <- company.members do
          %{
            name: one.name,
            role: one.role,
            level: me["level"],
            health: percent.(me["hp"], me["maxHp"]),
            mana: percent.(me["mana"], me["maxMana"])
          }
        end,
      mood: company.brain.mood,
      holding: company.holding,
      agreement: Talks.summary(company.agreement),
      autopilot: company.plot && autopilot(company, now),
      minutes: tenths.(now - company.since),
      fightingMinutes: tenths.(stats.fighting),
      experienceEach: stats.exp,
      deaths: stats.deaths,
      lowestHealth: floor(stats.lowest + 0.5),
      plan: strategist && strategist.plan,
      plansAsked: if(strategist, do: strategist.calls, else: 0),
      mainPrey: main
    }
  end

  defp autopilot(%{plot: plot} = company, now) do
    exp =
      with %{exp: exp} when is_number(exp) <- member(company, company.leader.name), do: exp, else: (_ -> plot.from.exp)

    %{
      around: Spot.json(plot.at),
      untilLevel: plot.until_level,
      minutes: floor((now - plot.since) / 6_000 + 0.5) / 10,
      levelsGained: company.leader.level - plot.from.level,
      experiencePerHour: floor((exp - plot.from.exp) * 3_600_000 / max(60_000, now - plot.since) + 0.5)
    }
  end
end
