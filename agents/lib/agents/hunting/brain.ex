defmodule Agents.Hunting.Brain do
  @moduledoc """
  The hunting brain: looks at a scene and answers with orders. No clock, no dice and no
  messages in here, so the same scenes always give the same orders.

  Casters choose where to stand by asking, for every tile a few steps away, what could be
  hit from there and what would hit them. Fighters stand where the monsters are and keep
  them there.

  A scene is `%{now: ms, units: [unit], foes: [foe], others: [tile]}`:

    * a unit has `id, role, level, magic, skill, attack, speed, at, hp, max_hp, mana,
      max_mana, shield, hasted, target, bag` and `guest`: played by somebody else, who is
      followed, healed and protected, never ordered around;
    * a foe has `id, name, at, hp` in per cent, and `prey`, whom it attacks, when known;
    * `others` are tiles taken by somebody else.

  An order is `%{by: id, do: what}` and what it needs: `:walk` a `path`, `:cast` the
  `words` with a `side`, on a foe or a `friend`, use a `:rune` (`item`, `on` or `at`),
  `:drink` an `item`, `:attack` the foe `on`.

  A duty is what was agreed with the companions of one role: `post` (`:front`, `:near`,
  `:back`, or `:hold` at `spot`), `pull`, how many monsters to fetch at a time, `wait`,
  to attack only what somebody holds, `guard`, whom to heal first, and `target` and
  `spare`, kinds of monster in small letters.
  """
  alias Agents.Hunting.{Aim, Arsenal, Ground, Params, Stance}
  import Ground, only: [gap: 2, index: 2, sign: 1]

  @respawn_ms 90_000
  @sight 8
  @group_ms 2050
  @heal_ms 1050
  # Steps that somebody in front keeps from the leader, and the furthest a puller goes.
  @ahead 5
  @pull_reach 13
  @pull_ms 14_000
  # How long the same den is walked to.
  @heading_ms 25_000
  @long_ago -1_000_000_000
  @far 0xFFFF

  defstruct [
    :ground,
    :dens,
    # What a monster's name stands for: a breed, or nil for one that is not hunted.
    :breeds,
    :params,
    # The person in charge, when several people hunt together.
    :leader,
    # Part of the map the plan asks for; the closest dens to it come first.
    :focus,
    :errand,
    :danger,
    :heading,
    mood: :roam,
    # Kinds of monsters the plan says to leave alone, in small letters.
    avoid: MapSet.new(),
    # Until when everybody is called back, by the leader or by the plan.
    retreat: nil,
    # Agreements with the leader, by role.
    duties: %{},
    # When each den was last seen empty, by its place.
    emptied: %{},
    heading_since: 0,
    gathering_since: 0,
    hands: %{},
    stubborn: %{},
    # Where the leader has been going.
    trail: %{from: {0, 0}, at: @long_ago, dx: 0, dy: 0}
  ]

  @hands %{
    attack: 0,
    heal: 0,
    support: 0,
    potion: 0,
    target: 0,
    walked: @long_ago,
    ready: %{},
    shield_at: @long_ago,
    shield_up: false
  }

  @doc """
  A brain for a ground and its dens, `%{at: tile, name: name}`. `breeds` answers a name
  with `%{hp, exp, speed, weak, close, far, reach}` or nil; see `Agents.Hunting.Breed`.
  """
  def new(ground, dens, breeds, params \\ Params.start()),
    do: settle(%__MODULE__{breeds: breeds, params: params}, ground, dens)

  @doc "Another piece of the map: what was known about the old one no longer applies."
  def settle(brain, ground, dens) do
    dens =
      for den <- dens do
        spot = index(ground, den.at)

        %{
          at: den.at,
          title: den.name,
          name: String.downcase(den.name),
          breed: brain.breeds.(den.name),
          spot: spot,
          key: {den.at, ground.z}
        }
      end

    # Who lives around each den does not change, so it is looked up once.
    dens = for den <- dens, do: Map.put(den, :around, Enum.filter(dens, &(&1.breed != nil and gap(&1.at, den.at) <= 7)))
    keys = MapSet.new(dens, & &1.key)
    emptied = Map.filter(brain.emptied, fn {key, _} -> key in keys end)
    %{brain | ground: ground, dens: dens, emptied: emptied, heading: nil, danger: nil, errand: nil}
  end

  @doc "How full a den is, from 0, just emptied, to 1, surely back."
  def fullness(brain, den, now) do
    case brain.emptied do
      %{^den => since} -> min(1, max(0, (now - since) / @respawn_ms))
      _ -> 1
    end
  end

  def front?(%{role: role}), do: role in [:knight, :monk]
  # Who has to watch the mana, and hides behind a shield made of it.
  defp caster?(%{role: role}), do: role in [:mage, :druid]

  @doc """
  Health in per cent. A mana shield turns mana into health for a caster, but only as much
  as it holds before it breaks.
  """
  def vigor(%{shield: false} = unit), do: percent(unit.hp, unit.max_hp)

  def vigor(unit) do
    holds = Arsenal.shield_holds(unit.level, unit.magic, unit.max_mana)
    percent(unit.hp + min(unit.mana, holds), unit.max_hp + holds)
  end

  @doc """
  The orders for a scene, and the brain that remembers it. Without `news` since the last
  time only hands are free to act: where to stand would come out the same.
  """
  def think(brain, scene, news \\ true)
  def think(brain, %{units: []}, _), do: {[], brain}

  def think(brain, %{now: now, units: units} = scene, news) do
    {foes, brain} = assess(brain, scene)
    brain = notice(brain, scene, foes)

    lead =
      Enum.find(units, &(&1.id == brain.leader)) || Enum.find(units, & &1.guest) || Enum.find(units, &front?/1) ||
        hd(units)

    brain = brain |> feel(scene, foes, lead) |> watch(lead, now)

    scene =
      Map.merge(scene, %{
        foes: foes,
        lead: lead,
        fronts: Enum.filter(units, &front?/1),
        firing: brain.mood in [:fight, :flee] or Enum.any?(foes, &(&1.hp < 100)),
        taken:
          MapSet.new(
            Enum.map(scene.foes, &index(brain.ground, &1.at)) ++
              Enum.map(scene.others, &index(brain.ground, &1)) ++ Enum.map(units, &index(brain.ground, &1.at))
          )
      })

    {orders, brain} =
      for unit <- units, not unit.guest, reduce: {[], brain} do
        state ->
          allowed = allowed(brain, unit, scene)
          state = survive(state, unit, scene)
          state = if scene.firing, do: strike(state, unit, allowed, now), else: state
          state = keep_target(state, unit, allowed, scene)
          if news, do: move(state, unit, scene), else: state
      end

    {Enum.reverse(orders), brain}
  end

  defp hands(brain, unit), do: Map.get(brain.hands, unit.id, @hands)

  defp busy(brain, unit, changes),
    do: %{brain | hands: Map.put(brain.hands, unit.id, Map.merge(hands(brain, unit), changes))}

  defp duty(brain, unit), do: Map.get(brain.duties, unit.role, %{})

  # ---- what is going on

  defp assess(brain, %{now: now, units: units} = scene) do
    {foes, stubborn} =
      Enum.reduce(scene.foes, {[], brain.stubborn}, fn foe, {foes, stubborn} ->
        breed = brain.breeds.(foe.name)

        if breed == nil or not Enum.any?(units, &(gap(&1.at, foe.at) <= @sight + 1)) do
          {foes, stubborn}
        else
          past = resistance(stubborn[foe.id], foe, units, now)
          stubborn = Map.put(stubborn, foe.id, past)

          if past.until > now do
            {foes, stubborn}
          else
            seen = Map.merge(foe, %{name: String.downcase(foe.name), breed: breed, left: breed.hp * foe.hp / 100})
            {[seen | foes], stubborn}
          end
        end
      end)

    {Enum.reverse(foes), %{brain | stubborn: forget(stubborn)}}
  end

  # Something nobody manages to hurt is behind a wall or on a ledge.
  defp resistance(past, foe, units, now) do
    cond do
      past == nil -> %{hp: foe.hp, since: now, until: 0}
      foe.hp < past.hp or not Enum.any?(units, &(&1.target == foe.id)) -> %{hp: foe.hp, since: now, until: past.until}
      now - past.since > 12_000 -> %{hp: foe.hp, since: now, until: now + 25_000}
      true -> past
    end
  end

  defp forget(stubborn) when map_size(stubborn) <= 300, do: stubborn
  defp forget(stubborn), do: stubborn |> Enum.sort_by(fn {_, past} -> past.since end) |> Enum.drop(150) |> Map.new()

  # Dens in view with nobody around them are empty from now on.
  defp notice(brain, %{now: now, units: units}, foes) do
    emptied =
      for den <- brain.dens,
          Enum.any?(units, &(gap(&1.at, den.at) <= 5)),
          not Enum.any?(foes, &(gap(&1.at, den.at) <= 5)),
          reduce: brain.emptied,
          do: (emptied -> Map.put(emptied, den.key, now))

    %{brain | emptied: emptied}
  end

  defp feel(%{retreat: until} = brain, %{now: now}, _, _) when until != nil and now < until, do: %{brain | mood: :flee}

  defp feel(brain, %{units: units}, foes, %{guest: true}) do
    met = fn foe ->
      foe.hp < 100 or foe.prey != nil or Enum.any?(units, &(gap(foe.at, &1.at) <= if(front?(&1), do: 7, else: 5)))
    end

    %{brain | mood: if(Enum.any?(foes, met), do: :fight, else: :rest)}
  end

  defp feel(brain, %{units: units}, [], _) do
    rest = brain.params.rest
    rest = if brain.mood == :rest, do: min(98, rest + 10), else: rest

    weary = fn unit ->
      percent(unit.hp, unit.max_hp) < 80 or (caster?(unit) and percent(unit.mana, unit.max_mana) < rest)
    end

    %{brain | mood: if(Enum.any?(units, weary), do: :rest, else: :roam)}
  end

  defp feel(brain, %{now: now, units: units}, foes, lead) do
    %{flee: flee, lure: lure, patience: patience} = brain.params
    weakest = units |> Enum.map(&vigor/1) |> Enum.min()
    near = Enum.count(foes, &(gap(&1.at, lead.at) <= 7))

    cond do
      weakest < flee or (brain.mood == :flee and weakest < min(90, flee + 25)) ->
        %{brain | mood: :flee}

      near == 0 ->
        %{brain | mood: if(brain.mood == :gather, do: :gather, else: :roam)}

      brain.mood == :fight ->
        brain

      true ->
        brain = if brain.mood == :gather, do: brain, else: %{brain | gathering_since: now}
        ready = near >= lure or (now - brain.gathering_since) / 1000 >= patience
        %{brain | mood: if(ready, do: :fight, else: :gather)}
    end
  end

  # Which way the leader is going, forgotten after a while of standing still.
  defp watch(%{trail: %{from: {fx, fy} = from}} = brain, %{at: {x, y} = at}, now) do
    case gap(from, at) do
      far when far < 3 -> brain
      far when far > 12 -> %{brain | trail: %{from: at, at: now, dx: 0, dy: 0}}
      _ -> %{brain | trail: %{from: at, at: now, dx: sign(x - fx), dy: sign(y - fy)}}
    end
  end

  # The monsters that the agreement lets this one attack.
  defp allowed(brain, unit, %{foes: foes, fronts: fronts, lead: lead}) do
    duty = duty(brain, unit)
    {spare, wait} = {duty[:spare], duty[:wait]}

    if spare || wait do
      holders = Enum.reject(fronts ++ [lead], &(&1.id == unit.id))

      Enum.filter(foes, fn foe ->
        cond do
          # Anybody may defend themselves.
          foe.prey == unit.id -> true
          spare && String.contains?(foe.name, spare) -> false
          true -> !wait or Enum.any?(holders, &(gap(&1.at, foe.at) <= 1))
        end
      end)
    else
      foes
    end
  end

  # ---- staying alive

  defp survive({_, brain} = state, unit, %{now: now} = scene) do
    hands = hands(brain, unit)
    state = if now >= hands.heal, do: heal(state, unit, scene), else: state
    state = if now >= hands.potion, do: drink(state, unit, now), else: state
    if now >= hands.support, do: support(state, unit, scene), else: state
  end

  defp heal({orders, brain} = state, unit, %{now: now} = scene) do
    health = percent(unit.hp, unit.max_hp)

    spell =
      if health < brain.params.heal,
        do: Enum.find(Arsenal.heals(unit.role), &(unit.level >= &1.level and unit.mana >= &1.mana))

    friend = hurt_friend(brain, unit, scene)

    {order, rest} =
      cond do
        spell && (friend == nil or health < friend.soon) ->
          {%{by: unit.id, do: :cast, words: spell.words}, spell[:rest] || @heal_ms}

        friend ->
          {%{by: unit.id, do: :cast, words: Arsenal.friend_heal().words, friend: friend.id}, @heal_ms}

        true ->
          {nil, 0}
      end

    if order, do: {[order | orders], busy(brain, unit, %{heal: now + rest})}, else: state
  end

  # Judged by the health left after the next second of blows, not by what it is now.
  defp hurt_friend(brain, %{role: :druid} = unit, %{units: units, foes: foes}) do
    spell = Arsenal.friend_heal()

    if unit.level >= spell.level and unit.mana >= spell.mana do
      favourite = duty(brain, unit)[:guard]
      leader = brain.leader || Enum.find_value(units, &(&1.guest && &1.id))

      for friend <- units, friend.id != unit.id, gap(friend.at, unit.at) <= spell.range do
        first = friend.role == favourite or (favourite == :leader and friend.id == leader)
        %{id: friend.id, soon: percent(friend.hp - pressure(friend, foes), friend.max_hp) - if(first, do: 15, else: 0)}
      end
      |> Enum.filter(&(&1.soon < brain.params.mend))
      |> Enum.min_by(& &1.soon, fn -> nil end)
    end
  end

  defp hurt_friend(_, _, _), do: nil

  # Damage a unit is likely to take in the next second.
  defp pressure(unit, foes) do
    Enum.reduce(foes, 0, fn foe, sum ->
      far = gap(foe.at, unit.at)

      if if(foe.prey == nil, do: far <= 1, else: foe.prey == unit.id),
        do: sum + (if(far <= 1, do: foe.breed.close, else: 0) + if(far <= foe.breed.reach, do: foe.breed.far, else: 0)),
        else: sum
    end)
  end

  defp drink({orders, brain} = state, unit, now) do
    caster = caster?(unit)

    kind =
      cond do
        not caster and percent(unit.hp, unit.max_hp) < brain.params.heal -> :health
        percent(unit.mana, unit.max_mana) < if(caster, do: brain.params.drink, else: 60) -> :mana
        true -> nil
      end

    potion =
      kind &&
        Enum.find(
          Arsenal.potions(unit.role),
          &(&1.of == kind and unit.level >= &1.level and Map.get(unit.bag, &1.name, 0) > 0)
        )

    if potion,
      do: {[%{by: unit.id, do: :drink, item: potion.name} | orders], busy(brain, unit, %{potion: now + @heal_ms})},
      else: state
  end

  defp support({orders, brain}, unit, %{now: now, units: units, foes: foes}) do
    hands = hands(brain, unit)
    {shield, challenge, haste} = {Arsenal.shield(), Arsenal.challenge(), Arsenal.haste(unit.role)}
    danger = Enum.any?(foes, &(gap(&1.at, unit.at) <= @sight))
    # A shield breaks after so much damage and cannot be raised again at once: in danger it
    # is renewed as soon as the spell is ready, not when it is already gone.
    up = hands.shield_up or unit.shield
    shield_ready = now - hands.shield_at >= shield.cooldown or (not unit.shield and not up)

    cond do
      caster?(unit) and danger and shield_ready and unit.level >= shield.level and unit.mana >= shield.mana ->
        {[%{by: unit.id, do: :cast, words: shield.words} | orders],
         busy(brain, unit, %{support: now + @group_ms, shield_at: now, shield_up: false})}

      unit.role == :knight and unit.level >= challenge.level and unit.mana >= challenge.mana and length(units) > 1 and
          Enum.any?(foes, &(gap(&1.at, unit.at) <= 1 and &1.prey != unit.id)) ->
        {[%{by: unit.id, do: :cast, words: challenge.words} | orders],
         busy(brain, unit, %{support: now + @group_ms, shield_up: up})}

      not unit.hasted and unit.mana >= haste.mana * 1.5 and
          (brain.mood in [:roam, :gather] or danger or Enum.any?(units, &(&1.guest and gap(&1.at, unit.at) > 4))) ->
        {[%{by: unit.id, do: :cast, words: haste.words} | orders],
         busy(brain, unit, %{support: now + @group_ms, shield_up: up})}

      up != hands.shield_up ->
        {orders, busy(brain, unit, %{shield_up: up})}

      true ->
        {orders, brain}
    end
  end

  # ---- hitting

  defp strike(state, _, [], _), do: state

  defp strike({orders, brain} = state, unit, foes, now) do
    hands = hands(brain, unit)

    if now >= hands.attack do
      arms = Aim.arms(brain.params, unit, foes, hands.ready, duty(brain, unit)[:target])

      case Aim.best(brain.ground, unit.at, Enum.map(foes, & &1.at), arms, now, 0, true) do
        {_, nil, _, _} ->
          state

        {_, blow, side, target} ->
          ready = Map.put(hands.ready, blow.name, now + blow.cooldown + 50)
          order = blow_order(unit, blow, side, target)
          {[order | orders], busy(brain, unit, %{attack: now + @group_ms, ready: ready})}
      end
    else
      state
    end
  end

  defp blow_order(unit, %{gold: gold} = blow, _, target) when gold > 0,
    do: Map.merge(%{by: unit.id, do: :rune, item: blow.name}, target)

  defp blow_order(unit, blow, side, target) do
    order = Map.merge(%{by: unit.id, do: :cast, words: blow.name}, target)
    if blow.aim == :wave, do: Map.put(order, :side, side), else: order
  end

  # The one to hit with the weapon: the closest to dying among those in reach.
  defp keep_target({orders, brain} = state, unit, foes, %{now: now, firing: firing}) do
    if now < hands(brain, unit).target or not (firing or front?(unit)) do
      state
    else
      reach = weapon_reach(unit)
      wanted = duty(brain, unit)[:target]
      first = fn foe -> if wanted && String.contains?(foe.name, wanted), do: 0, else: 1 end
      near = Enum.filter(foes, &(gap(&1.at, unit.at) <= reach))
      current = Enum.find(near, &(&1.id == unit.target))
      choice = Enum.min_by(near, &{first.(&1), &1.left, &1.id}, fn -> nil end)

      cond do
        choice == nil or (current && first.(current) == first.(choice) && current.left <= choice.left * 1.5) -> state
        choice.id == unit.target -> {orders, busy(brain, unit, %{target: now + 400})}
        true -> {[%{by: unit.id, do: :attack, on: choice.id} | orders], busy(brain, unit, %{target: now + 400})}
      end
    end
  end

  def weapon_reach(%{role: :paladin}), do: 6
  def weapon_reach(unit), do: if(front?(unit), do: 1, else: 3)

  # ---- moving

  defp move({orders, brain} = state, unit, %{now: now, lead: lead} = scene) do
    if now - hands(brain, unit).walked < 180 do
      state
    else
      {goal, brain} = goal(brain, unit, scene)
      threats = Enum.filter(scene.foes, &(gap(&1.at, unit.at) <= @sight + 1))
      duty = Map.get(brain.duties, unit.role)

      {asked, brain} =
        if unit.id != lead.id and brain.mood != :flee and duty != nil,
          do: posted(brain, unit, duty, scene),
          else: {nil, brain}

      {path, brain} = if asked, do: {asked, brain}, else: decide(brain, unit, threats, goal, scene)

      if path in [nil, []],
        do: {orders, brain},
        else: {[%{by: unit.id, do: :walk, path: path} | orders], busy(brain, unit, %{walked: now})}
    end
  end

  defp goal(brain, %{id: id} = unit, %{lead: %{id: id}} = scene) do
    if brain.mood in [:roam, :gather] do
      {goal, brain} = destination(brain, scene)
      # Friends that fell behind are waited for.
      {if(Enum.any?(scene.units, &(gap(&1.at, unit.at) > 9)), do: nil, else: goal), brain}
    else
      {nil, brain}
    end
  end

  defp goal(brain, unit, %{lead: lead}) do
    away = gap(unit.at, lead.at) > if(front?(unit), do: 6, else: 4)
    {if(away or brain.mood != :fight, do: lead.at), brain}
  end

  defp decide(%{mood: :flee} = brain, unit, _, goal, %{lead: lead, taken: taken} = scene) do
    if unit.id == lead.id or goal == nil do
      brain = dangers(brain, scene)
      {brain.ground |> Ground.escape(unit.at, brain.danger.map, taken) |> Enum.take(10), brain}
    else
      {downhill(brain.ground, unit.at, goal, taken, 6), brain}
    end
  end

  defp decide(brain, unit, threats, goal, %{lead: lead, taken: taken} = scene) do
    path =
      cond do
        front?(unit) -> stand(brain, unit, threats, goal, scene)
        threats != [] -> Stance.choose(brain, unit, threats, goal, {duty(brain, unit), hands(brain, unit)}, scene)
        goal == nil -> nil
        gap(goal, unit.at) > keep(brain, unit, lead) -> downhill(brain.ground, unit.at, goal, taken, 8)
        true -> nil
      end

    {path, brain}
  end

  defp keep(_, %{id: id}, %{id: id}), do: 0
  defp keep(brain, unit, _), do: if(duty(brain, unit)[:post] == :back, do: 5, else: 3)

  # The den worth walking to: how full it probably is against how far it lies.
  defp destination(brain, %{now: now, units: units, lead: lead}) do
    current = brain.heading
    settled = now - brain.heading_since < @heading_ms

    if current && settled && gap(current.at, lead.at) > 3 && presence(brain, current, now) > 0.2 do
      {current.at, brain}
    else
      pool = Enum.reduce(units, 0, &(&2 + &1.max_hp + if(&1.shield, do: &1.max_mana, else: 0)))
      limit = pool * brain.params.courage / 100
      here = Ground.field(brain.ground, lead.at)
      # Advice to avoid what lives everywhere here would mean standing still.
      picky = Enum.any?(brain.dens, &(&1.name not in brain.avoid))

      {_, best} =
        Enum.reduce(brain.dens, {-1, nil}, fn den, {score, _} = best ->
          far = Ground.at(here, den.spot)
          tired = current != nil and den.key == current.key and den.name == current.name and not settled

          if far == @far or tired or (picky and Enum.any?(den.around, &(&1.name in brain.avoid))) do
            best
          else
            {crowd, harm} = company_of(brain, den, now)
            detour = if brain.focus, do: 2 * gap(brain.focus, den.at), else: 0
            worth = (crowd + 1) / :math.pow(far + detour + 6, brain.params.wander)
            if harm <= limit and worth > score, do: {worth, den}, else: best
          end
        end)

      if best, do: {best.at, %{brain | heading: best, heading_since: now}}, else: {nil, brain}
    end
  end

  defp presence(brain, den, now) do
    full = fullness(brain, den.key, now)
    full * full
  end

  # What probably waits around a den: the experience, and the harm it does in a second.
  defp company_of(brain, den, now) do
    Enum.reduce(den.around, {0, 0}, fn other, {crowd, harm} ->
      present = presence(brain, other, now)
      {crowd + present * other.breed.exp, harm + present * (other.breed.close * 0.5 + other.breed.far)}
    end)
  end

  # Where the agreement puts somebody: a way to go, nothing to stay, or nil to decide alone.
  defp posted(brain, unit, %{post: :hold, spot: spot}, %{taken: taken}) when spot != nil,
    do: {if(spot == unit.at, do: [], else: downhill(brain.ground, unit.at, spot, taken, 8)), brain}

  defp posted(brain, unit, duty, scene) do
    close = Enum.filter(scene.foes, &(gap(&1.at, unit.at) <= 2 or &1.prey == unit.id))

    cond do
      (duty[:pull] || 0) > 0 -> pull(brain, unit, duty.pull, close, scene)
      duty[:post] == :front -> {lead_the_way(brain, unit, close, scene), brain}
      true -> {nil, brain}
    end
  end

  # Goes for some monsters, and brings them slowly enough to be followed.
  defp pull(brain, unit, count, close, %{now: now, lead: lead, foes: foes, taken: taken}) do
    ground = brain.ground
    back = fn -> downhill(ground, unit.at, lead.at, taken, 2) end
    away = Ground.at(Ground.field(ground, lead.at), index(ground, unit.at))
    health = percent(unit.hp, unit.max_hp)
    returning = brain.errand != nil and brain.errand.back

    if returning and away > 2 and close != [] do
      {back.(), brain}
    else
      errand = if returning, do: nil, else: brain.errand
      quiet = not Enum.any?(foes, &(gap(&1.at, lead.at) <= 4))
      errand = errand || if(quiet and health > 75 and gap(unit.at, lead.at) <= 6, do: %{back: false, since: now})
      late = errand != nil and now - errand.since > @pull_ms

      cond do
        errand == nil ->
          {nil, %{brain | errand: nil}}

        length(close) >= count or health < 60 or (late and close != []) ->
          {back.(), %{brain | errand: %{errand | back: true}}}

        true ->
          brain = %{brain | errand: if(late, do: nil, else: errand)}

          next =
            nearest(ground, unit, Enum.filter(foes -- close, &(gap(&1.at, lead.at) <= @pull_reach)), 14, fn _ -> 0 end) ||
              ahead(brain, lead, now, @pull_reach)

          cond do
            next -> {downhill(ground, unit.at, next, taken, 4), brain}
            close != [] -> {back.(), brain}
            true -> {nil, brain}
          end
      end
    end
  end

  # Monsters come first; whoever leads the way goes for those that show up.
  defp lead_the_way(brain, unit, close, %{now: now, lead: lead, foes: foes, taken: taken}) do
    ground = brain.ground

    met =
      nearest(ground, unit, Enum.filter(foes, &(gap(&1.at, unit.at) <= 7 and gap(&1.at, lead.at) <= 11)), 12, & &1.id)

    cond do
      met != nil ->
        beside = Enum.any?(close, &(gap(&1.at, unit.at) <= 1))

        if front?(unit) and not beside and Ground.steps(ground, unit.at, met) > 1,
          do: downhill(ground, unit.at, met, taken, 4)

      # Numbers come before atoms, so nobody gets there counts as further than anything.
      Ground.steps(ground, lead.at, unit.at) >= @ahead + 2 ->
        if gap(unit.at, lead.at) > @ahead + 4, do: downhill(ground, unit.at, lead.at, taken, 4), else: []

      next = ahead(brain, lead, now, @ahead + 1) ->
        downhill(ground, unit.at, next, taken, 4)

      true ->
        []
    end
  end

  # Where the foe with the fewest steps to walk stands, if it takes less than `limit`.
  defp nearest(ground, unit, foes, limit, tie) do
    foes
    |> Enum.map(&{Ground.steps(ground, unit.at, &1.at), tie.(&1), &1.at})
    |> Enum.filter(fn {steps, _, _} -> steps < limit end)
    |> Enum.min_by(fn {steps, tie, _} -> {steps, tie} end, fn -> nil end)
    |> then(&(&1 && elem(&1, 2)))
  end

  # A tile at most `reach` steps before the leader: towards a full den, else the way they
  # were going.
  defp ahead(brain, lead, now, reach) do
    %{ground: ground, trail: trail} = brain
    # A leader that this brain moves has already chosen.
    goal = if not lead.guest and brain.heading, do: brain.heading.at, else: likely(brain, lead, now)
    goal = goal || straight(ground, lead.at, trail, reach)
    # Along the leader's own way there, so that nobody has to look for whoever is in front.
    goal && ground |> downhill(lead.at, goal, MapSet.new(), reach) |> List.last()
  end

  defp likely(brain, %{at: {x, y} = at}, now) do
    field = Ground.field(brain.ground, at)

    {_, goal} =
      Enum.reduce(brain.dens, {0, nil}, fn %{at: {dx, dy}} = den, {score, _} = best ->
        steps = Ground.at(field, den.spot)

        if steps > 45 or den.name in brain.avoid do
          best
        else
          along = (sign(dx - x) * brain.trail.dx + sign(dy - y) * brain.trail.dy) / 2
          worth = presence(brain, den, now) * (1 + along * 0.8) / (steps + 4)
          if worth > score, do: {worth, den.at}, else: best
        end
      end)

    goal
  end

  defp straight(_, _, %{dx: 0, dy: 0}, _), do: nil

  defp straight(ground, {x, y}, %{dx: dx, dy: dy}, reach) do
    Enum.find_value(reach..2//-1, fn n ->
      if Ground.open?(ground, x + dx * n, y + dy * n), do: {x + dx * n, y + dy * n}
    end)
  end

  # How much it hurts to be on each tile: around dens that are probably full, and around
  # what is in sight.
  defp dangers(%{danger: %{at: at}} = brain, %{now: now}) when now - at < 600, do: brain

  defp dangers(brain, %{now: now, foes: foes}) do
    from_dens =
      for %{breed: breed} = den when breed != nil <- brain.dens, full = fullness(brain, den.key, now), full > 0.3 do
        {den.at, full * (breed.close + breed.far) / 40}
      end

    from_foes = for foe <- foes, do: {foe.at, (foe.breed.close + foe.breed.far) / 25}

    map =
      for {{x, y}, harm} <- from_dens ++ from_foes, dy <- -7..7, dx <- -7..7, reduce: %{} do
        map ->
          case Ground.index(brain.ground, x + dx, y + dy) do
            -1 ->
              map

            tile ->
              more = harm * (1 - max(abs(dx), abs(dy)) / 8)
              Map.update(map, tile, more, &(&1 + more))
          end
      end

    %{brain | danger: %{at: now, map: map}}
  end

  # Follows the shortest way for a few steps, around whoever is in it.
  defp downhill(ground, from, goal, taken, steps),
    do: downhill(ground, Ground.field(ground, goal), from, taken, steps, 2)

  # The first step may go around somebody: `slack` is how much longer the way may get.
  defp downhill(_, _, _, _, 0, _), do: []

  defp downhill(ground, field, {x, y} = here, taken, steps, slack) do
    index = index(ground, here)
    far = Ground.at(field, index)

    if index < 0 or far == 0 do
      []
    else
      {_, next, _} =
        Enum.reduce(Arsenal.sides(), {far + slack, nil, nil}, fn {dx, dy}, {least, _, _} = best ->
          tile = Ground.index(ground, x + dx, y + dy)

          if tile >= 0 and Ground.open?(ground, x + dx, y + dy) do
            steps = Ground.at(field, tile)
            if steps < least and (steps == 0 or tile not in taken), do: {steps, {x + dx, y + dy}, tile}, else: best
          else
            best
          end
        end)

      if next == nil or index(ground, next) in taken,
        do: [],
        else: [next | downhill(ground, field, next, taken, steps - 1, 0)]
    end
  end

  # Fighters go to the monsters, first of all to those that are after a friend.
  defp stand(%{mood: :fight} = brain, unit, foes, goal, %{lead: lead, taken: taken}) do
    ground = brain.ground
    loose = &(&1.prey != nil and &1.prey != unit.id)
    ahead = unit.id != lead.id and duty(brain, unit)[:post] == :front
    near = Enum.filter(foes, &(gap(&1.at, lead.at) <= 7 or (ahead and gap(&1.at, unit.at) <= 2)))
    beside = Enum.filter(near, &(gap(&1.at, unit.at) <= 1))

    # A loose one that is already in reach comes over with the next challenge.
    unless (beside != [] and not Enum.any?(near, loose)) or Enum.any?(beside, loose) do
      wanted =
        near
        |> Enum.map(&{less(Ground.steps(ground, unit.at, &1.at), if(loose.(&1), do: 4, else: 0)), &1.id, &1.at})
        |> Enum.filter(fn {steps, _, _} -> steps < 14 end)
        |> Enum.min(fn -> nil end)

      case wanted do
        {_, _, at} -> downhill(ground, unit.at, at, taken, 4)
        nil -> if goal && gap(goal, unit.at) > 2, do: downhill(ground, unit.at, goal, taken, 6)
      end
    end
  end

  defp stand(brain, unit, _, goal, %{lead: lead, taken: taken}) do
    if goal && gap(goal, unit.at) > if(unit.id == lead.id, do: 0, else: 2),
      do: downhill(brain.ground, unit.at, goal, taken, 6)
  end

  defp less(:infinity, _), do: :infinity
  defp less(steps, by), do: steps - by

  # ---- small things

  defp percent(part, whole) when whole > 0, do: part * 100 / whole
  defp percent(_, _), do: 100
end
