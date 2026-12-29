defmodule Agents.Hunting.Party do
  @moduledoc """
  One party in the world: hires the companions of a leader, dresses them, carries out what
  `Agents.Hunting.Company` decides and sends everybody home at the end. One process each,
  which plays the companions: they fall with it, and `Agents.Hunting.Parties` begins again.
  """
  use GenServer, restart: :temporary
  require Logger
  alias Agents.{Body, Clock, Guide, Link, Model, Spot, Walk}
  alias Agents.Hunting.{Company, Grounds, Roster, Talks}

  # News is always looked at when it comes. In between, the clock asks for another look, but
  # not right after one.
  @tick 100
  @soonest 60
  @watch 5_000
  @away 90_000
  # Whoever died is back after a moment. The world may also be starting again.
  @return 4_000
  @return_at_leisure 20_000
  # Companions this close to their leader are dressed where they stand.
  @dress_near 13
  # A bag without room is left alone for a while.
  @full_bag 60_000
  @levels 8..600
  @called %{knight: "knight", druid: "druid", paladin: "paladin", mage: "sorcerer", monk: "monk"}

  @doc """
  Options: `leader` (`%{id: _, name: _, role: _, level: _}`) at `at`, the `band` that serves
  them, `agreement`, `tactics`, and `tools` with the `:key` and the `:gateway` of the model,
  the `:accounts` and who is told what to keep, `:keeper`.
  """
  def start_link(options), do: GenServer.start_link(__MODULE__, Map.new(options))

  @doc "Hires these roles, those still missing, and calls the others to the leader: the names of who came."
  def hire(party, roles, people), do: GenServer.call(party, {:hire, roles, people}, 60_000)

  @doc "Roles that are filled, and whether they were built for a leader of quite another level."
  def staff(party, level), do: GenServer.call(party, {:staff, level})

  @doc "The brain plays the leader, too, around a place: `{:ok, %{monster => dens}}` or `{:error, reason}`."
  def drive(party, at, radius, until_level), do: GenServer.call(party, {:drive, at, radius, until_level}, 60_000)

  @doc "Gives the leader back: whether there was anything to give back."
  def hand_over(party), do: GenServer.call(party, :hand_over)

  @doc "Everybody goes home, and the process has ended when this returns."
  def dismiss(party) do
    ref = Process.monitor(party)
    :ok = GenServer.call(party, :dismiss, 60_000)

    receive do
      {:DOWN, ^ref, :process, _, _} -> :ok
    end
  end

  def report(party), do: GenServer.call(party, :report)

  # ---- the process

  @impl true
  def init(options) do
    # Like the clock on the wall, which the brain is used to, but never going back.
    epoch = System.os_time(:millisecond) - Clock.now()
    now = Clock.now() + epoch
    company = Company.new(options.leader, options.tactics, options.agreement, now) |> Company.locate(options.at, now)
    :ok = Link.think()
    Process.send_after(self(), :tick, @tick)
    Process.send_after(self(), :watch, @watch)

    {:ok,
     %{
       company: company,
       epoch: epoch,
       band: options.band,
       tools: options.tools,
       people: [],
       # What each companion was last dressed in, `%{name => outfit}`.
       dressed: %{},
       # What runs beside this process: `%{ref => what for}`, and walks as `%{name => {pid, ref, {goal, options}}}`.
       work: %{},
       walks: %{},
       # Whoever waits for companions: `{from, how many are on their way, names}`.
       hiring: nil,
       # Of whom the world has spoken since the last look, and the round that is not complete:
       # `{number, whose news is missing}`.
       told: MapSet.new(),
       round: nil,
       looked_at: now - 1_000,
       bag_full_until: nil,
       # The leader has died and the companions went on in the old party.
       scattered: false,
       placed: true,
       # Why the last look failed.
       trouble: nil,
       closing: nil
     }}
  end

  @impl true
  def handle_call({:staff, level}, _, state) do
    companions = Company.companions(state.company)
    level = fitting(level)
    outgrown = Enum.any?(companions, &(&1.me != nil and abs(&1.me["level"] - level) > max(5, level * 0.15)))
    {:reply, {Enum.map(companions, & &1.role), outgrown}, state}
  end

  def handle_call({:hire, _, _}, _, %{hiring: hiring, closing: closing} = state) when hiring != nil or closing != nil,
    do: {:reply, {:error, :busy}, state}

  def handle_call({:hire, roles, people}, from, state) do
    for %{me: %{}} = member <- Company.companions(state.company), do: call_over(state, member)
    state = Enum.reduce(roles, %{state | people: people}, &send_for/2)
    {:noreply, hired(%{state | hiring: {from, length(roles), []}})}
  end

  def handle_call({:drive, at, radius, until_level}, from, state) do
    %{name: name} = state.company.leader

    {:noreply,
     work(state, {:survey, from, until_level}, fn ->
       with %{} = me <- Body.state(name),
            {:ok, hunt} <- plan(me, at, radius),
            do: {:ok, hunt},
            else: (
              nil -> {:error, :gone}
              error -> error
            )
     end)}
  end

  def handle_call(:hand_over, _, state), do: {:reply, state.company.plot != nil, state |> release() |> keep()}
  def handle_call(:report, _, state), do: {:reply, Company.report(state.company, now(state)), state}
  def handle_call(:dismiss, _, %{closing: from} = state) when from != nil, do: {:reply, :ok, state}
  def handle_call(:dismiss, from, state), do: {:noreply, close(state, from)}

  # Asked by the walks of those who follow.
  def handle_call(:leader, _, state), do: {:reply, state.company.leader_at, state}

  @impl true
  def handle_info(:tick, state) do
    Process.send_after(self(), :tick, @tick)
    {:noreply, if(now(state) - state.looked_at >= @soonest, do: look(state), else: state)}
  end

  # What the world says comes for all in one piece: one look after the last of them.
  def handle_info({:body, name, me}, state) do
    before = Company.member(state.company, name)
    state = %{state | told: MapSet.put(state.told, name), company: Company.see(state.company, name, me)}

    cond do
      before == nil or not before.companion or before.me == nil == (me == nil) -> state
      me == nil -> bring_back(state, name, @return)
      # What they were given while dying is gone.
      true -> dress(update_in(state.dressed, &Map.delete(&1, name)))
    end
    |> play_round()
  end

  # Everybody has to be seen in the same moment: whoever decides with the news of one and
  # the old places of the others sends them where nobody is any more.
  def handle_info({:round, number, names}, state) do
    names = for %{name: name} <- state.company.members, name in names, into: MapSet.new(), do: name
    play_round(%{state | round: {number, names}})
  end

  def handle_info({:happened, name, %{type: type} = event}, state) do
    leads = name == state.company.leader.name

    cond do
      state.closing ->
        {:noreply, state}

      type == :died and leads ->
        {:noreply, leader_died(state)}

      type == :died ->
        {:noreply, %{state | company: Company.fell(state.company), dressed: Map.delete(state.dressed, name)}}

      leads ->
        {:noreply, state}

      true ->
        {:noreply, act(state, Company.hear(state.company, name, event, now(state)))}
    end
  end

  def handle_info(:watch, state) do
    Process.send_after(self(), :watch, @watch)
    {:noreply, if(state.closing, do: state, else: watch(state))}
  end

  def handle_info({:bring_back, name, wait}, state) do
    member = Company.member(state.company, name)

    if state.closing == nil and member != nil and member.me == nil,
      do: {:noreply, work(state, {:return, name, wait}, fn -> Body.enter(name, true) end)},
      else: {:noreply, state}
  end

  def handle_info({ref, result}, state) when is_map_key(state.work, ref) do
    Process.demonitor(ref, [:flush])
    {what, state} = pop_in(state.work[ref])
    done(what, result, state)
  end

  def handle_info({:DOWN, ref, :process, _, reason}, state) when is_map_key(state.work, ref) do
    {what, state} = pop_in(state.work[ref])
    done(what, {:error, reason}, state)
  end

  def handle_info(_, state), do: {:noreply, state}

  @doc "For `Agents.Upgrade`: a walk would go on with the old code until it ends."
  def renew(state), do: state.walks |> Map.keys() |> Enum.reduce(state, &renew(&2, &1))

  # ---- beside this process, for whatever takes a while

  defp work(state, what, how), do: state |> start(what, how) |> elem(1)

  defp start(state, what, how) do
    %{ref: ref, pid: pid} = Task.Supervisor.async_nolink(Agents.Tasks, how)
    {pid, put_in(state.work[ref], what)}
  end

  defp done({:hire, role}, result, state), do: {:noreply, arrived(state, role, result)}

  defp done({:survey, from, until_level}, result, state) do
    with {:ok, hunt} <- result, %{} = me <- Body.follow(state.company.leader.name) do
      GenServer.reply(from, {:ok, Enum.frequencies_by(hunt.dens, & &1.name)})
      take_in_hand(me)
      {:noreply, keep(%{state | company: Company.drive(state.company, me, hunt, until_level, now(state))})}
    else
      nil -> refuse(from, :gone, state)
      {:error, reason} -> refuse(from, reason, state)
    end
  end

  defp done({:walk, name, ref}, result, state) do
    # One that was called off may end after the next has begun.
    walks = if match?({_, ^ref, _}, state.walks[name]), do: Map.delete(state.walks, name), else: state.walks
    state = %{state | walks: walks}
    result = if result == :halted, do: :ok, else: result
    {:noreply, act(state, Company.arrived(state.company, name, ref, result, now(state)))}
  end

  defp done({:return, _, _}, :ok, state), do: {:noreply, state}

  defp done({:return, name, wait}, {:error, reason}, state) do
    Logger.warning("[party] #{name} is not back yet: #{inspect(reason)}")
    Process.send_after(self(), {:bring_back, name, if(wait == @return, do: @return, else: @return_at_leisure)}, wait)
    {:noreply, state}
  end

  defp done({:dress, name}, result, state) do
    with {:error, reason} <- result do
      Logger.warning("[party] #{name} could not be dressed: #{inspect(reason)}")
      {:noreply, update_in(state.dressed, &Map.delete(&1, name))}
    else
      _ -> {:noreply, state}
    end
  end

  defp done(:gather, result, state), do: {:noreply, %{state | scattered: result != :ok}}

  defp done(:place, result, state) do
    state = %{state | placed: true}

    case result do
      {:ok, %{"online" => true, "level" => level} = place} ->
        company = Company.locate(state.company, Spot.at(place), now(state))
        {:noreply, %{state | company: put_in(company.leader.level, max(company.leader.level, level))}}

      {:ok, _} ->
        gone? = now(state) - state.company.leader_seen_at > @away
        {:noreply, if(gone? and state.closing == nil, do: close(state, nil), else: state)}

      _ ->
        {:noreply, state}
    end
  end

  defp done({:give, name}, result, state) do
    case result do
      :full ->
        # Said once, not every minute.
        if state.bag_full_until == nil,
          do:
            Body.note(
              name,
              :message,
              "Your bags are full or too heavy: the party cannot hand you more potions and runes."
            )

        {:noreply, %{state | bag_full_until: now(state) + @full_bag}}

      _ ->
        {:noreply, state}
    end
  end

  defp done({:plan, question}, result, state) do
    answer = if is_map(result), do: result
    {:noreply, act(state, Company.planned(state.company, answer, question, now(state)))}
  end

  defp done({:discuss, question}, result, state) do
    answer = if is_map(result), do: result
    {:noreply, act(state, Company.answered(state.company, answer, question, now(state)))}
  end

  defp done({:lever, name}, result, state),
    do: {:noreply, act(state, {Company.pulled(state.company, name, result), state.company})}

  defp done(:retire, _, state) do
    if :retire in Map.values(state.work) do
      {:noreply, state}
    else
      if state.closing != :nobody, do: GenServer.reply(state.closing, :ok)
      # Not :normal, for the bodies of the companions to end, too.
      {:stop, :shutdown, state}
    end
  end

  defp done(_, _, state), do: {:noreply, state}

  defp refuse(from, reason, state) do
    GenServer.reply(from, {:error, reason})
    {:noreply, state}
  end

  # ---- hiring

  defp send_for(role, state) do
    companion = Enum.find(state.band, &(&1.role == role))
    embody(companion.name)
    %{leader: leader, leader_at: at} = state.company
    accounts = state.tools.accounts
    work(state, {:hire, role}, fn -> enter(companion, leader, at, accounts) end)
  end

  # Linked: a body that falls takes the party with it.
  defp embody(name) do
    with {:error, {:already_started, pid}} <- Body.start_link(name: name),
         {:links, links} = Process.info(self(), :links),
         true <- pid not in links do
      # Of a party that has just ended: any moment now.
      ref = Process.monitor(pid)

      receive do
        {:DOWN, ^ref, :process, _, _} -> embody(name)
      after
        2_000 -> exit({:taken, name})
      end
    end
  end

  defp enter(%{name: name, role: role} = companion, leader, at, accounts) do
    level = fitting(leader.level)
    login = "companhia-" <> (name |> String.downcase() |> String.replace(~r/[^a-z]+/, "-"))
    id = accounts.player(companion, String.slice(login, 0, 24))
    # Left behind by an earlier life of this service?
    if Body.state(name) || (Body.next_update(name, 400) && Body.state(name)), do: retire(name)
    accounts.tailor(id, companion.vocation, Roster.recruit(role, level), at)

    with :ok <- Body.enter(name, true),
         {:ok, _} <- muster(name, leader.id, %{gear: Roster.gear(role, level), bag: Roster.supplies(role, level)}) do
      Body.look_in_bags(name)
      {:ok, name}
    end
  end

  defp arrived(state, role, result) do
    {from, left, names} = state.hiring

    {names, state} =
      with {:ok, name} <- result, %{} = me <- Body.follow(name) do
        take_in_hand(me)
        company = Company.add(state.company, name, role, true, me, now(state))
        {["#{name} (#{@called[role]})" | names], dressed(%{state | company: company}, name, role, me["level"])}
      else
        problem ->
          Logger.error("[party] #{state.company.leader.name}: no #{role}: #{inspect(problem)}")
          {names, state}
      end

    hired(%{state | hiring: {from, left - 1, names}})
  end

  defp hired(%{hiring: {from, 0, names}} = state) do
    GenServer.reply(from, {:ok, Enum.sort(names)})
    keep(%{state | hiring: nil})
  end

  defp hired(state), do: state

  defp fitting(level), do: level |> max(@levels.first) |> min(@levels.last)

  defp muster(name, leader, more) do
    with %{"id" => id} <- Body.state(name),
         do: Link.order("muster", Map.merge(%{id: id, leader: leader}, more)),
         else: (nil -> {:error, "#{name} is not in the world"})
  end

  # ---- the end

  defp close(state, from) do
    state = release(state)
    names = Enum.map(Company.companions(state.company), & &1.name)
    send(state.tools.keeper, {:ending, self(), snapshot(state), Company.report(state.company, now(state))})
    company = Enum.reduce(names, state.company, &Company.release(&2, &1))
    state = Enum.reduce(names, %{state | company: company, closing: from || :nobody}, &halt(&2, &1, false))
    # At least one, for the end to come.
    Enum.reduce(names, work(state, :retire, fn -> :ok end), fn name, state ->
      work(state, :retire, fn -> retire(name) end)
    end)
  end

  defp retire(name) do
    Body.order(name, "party", %{action: "leave"})
    Body.leave(name)
    gone(name, 20)
  end

  defp gone(_, 0), do: :ok

  defp gone(name, patience),
    do: if(Body.state(name), do: Body.next_update(name, 200) && gone(name, patience - 1), else: :ok)

  # ---- what the company decides

  defp now(state), do: Clock.now() + state.epoch

  defp play_round(%{round: {number, names}} = state) do
    if MapSet.subset?(names, state.told) do
      state = %{state | round: nil, told: MapSet.new()}
      state = if MapSet.size(names) > 0, do: look(state), else: state
      Link.thought(number)
      {:noreply, state}
    else
      {:noreply, state}
    end
  end

  defp play_round(state), do: {:noreply, state}

  defp look(%{closing: nil} = state) do
    now = now(state)
    state = %{state | looked_at: now}

    try do
      Company.look(state.company, now)
    rescue
      # Sending everybody home and hiring them again would not make it any better: the
      # reflexes take over until a look succeeds.
      error ->
        said = Exception.message(error)
        if state.trouble != said, do: Logger.error("[party] " <> Exception.format(:error, error, __STACKTRACE__))
        %{state | trouble: said}
    else
      decided -> act(state, decided)
    end
  end

  defp look(state), do: state

  defp act(state, {acts, company}), do: Enum.reduce(acts, %{state | company: company}, &carry_out/2)

  defp carry_out({:order, name, op, args}, state) do
    with id when id != nil <- id(state, name), do: Link.send_order(op, args, id)
    state
  end

  defp carry_out({:mind, name, who}, state) do
    Body.mind(name, who)
    state
  end

  defp carry_out({:walk, name, goal, options, ref}, state) do
    party = self()
    to = if goal == :leader, do: fn -> GenServer.call(party, :leader) end, else: goal
    {pid, state} = start(state, {:walk, name, ref}, fn -> Walk.to(name, to, options) end)
    put_in(state.walks[name], {pid, ref, {goal, options}})
  end

  defp carry_out({:halt, name}, state), do: halt(state, name, true)

  defp carry_out({:regroup, name}, state) do
    leader = state.company.leader.id
    work(state, :regroup, fn -> muster(name, leader, %{near: 1}) end)
  end

  defp carry_out({:supply, name, items}, state) do
    id = id(state, name)

    work(state, :supply, fn ->
      with {:ok, _} <- Link.order("supply", %{id: id, bag: items}), do: Body.look_in_bags(name)
    end)
  end

  defp carry_out({:give, name, items}, state) do
    if state.bag_full_until != nil and now(state) < state.bag_full_until,
      do: state,
      else: work(state, {:give, name}, fn -> give(name, items) end)
  end

  defp carry_out({:say, name, text, to}, state) do
    args = if to, do: %{text: text, mode: "private", to: to}, else: %{text: text}
    carry_out({:order, name, "say", args}, state)
  end

  defp carry_out({:plan, {system, prompt, _} = question}, state) do
    tools = state.tools
    work(state, {:plan, question}, fn -> Model.ask(system, prompt, tools, for_person: false, temperature: 0.2) end)
  end

  defp carry_out({:discuss, question}, state) do
    tools = state.tools
    work(state, {:discuss, question}, fn -> discuss(question, tools) end)
  end

  defp carry_out({:lever, name, args}, state),
    do: work(state, {:lever, name}, fn -> Agents.Acts.act(name, "use", args, 600) end)

  defp carry_out({:stranded, name}, state) do
    stop(
      state,
      name,
      "The hunt on autopilot stopped: there is no known way to it. Choose another place, or get there first and start it there.",
      "Não achei caminho até a hunt, então desliguei o piloto automático. Vai até lá e chama de novo."
    )
  end

  defp carry_out(:agreed, state), do: keep(state)

  defp carry_out(:dismiss, state) do
    if state.closing == nil do
      tell(state, "Party dispensada. Valeu pela hunt!")
      close(state, nil)
    else
      state
    end
  end

  defp id(%{company: %{leader: %{name: name, id: id}}}, name), do: id
  defp id(state, name), do: with(%{me: %{"id" => id}} <- Company.member(state.company, name), do: id, else: (_ -> nil))

  # The same walk again, from where the character is.
  defp renew(state, name) do
    {pid, ref, {goal, options}} = state.walks[name]
    what = {:walk, name, ref}
    {[old], work} = Enum.split_with(state.work, &(elem(&1, 1) == what))
    Process.demonitor(elem(old, 0), [:flush])
    Process.exit(pid, :kill)
    carry_out({:walk, name, goal, options, ref}, %{state | work: Map.new(work)})
  end

  defp halt(state, name, tell) do
    {walk, walks} = Map.pop(state.walks, name)
    with {pid, _, _} <- walk, do: Process.exit(pid, :kill)
    # The steps already ordered would still be taken.
    id = id(state, name)
    if tell and id, do: Link.send_order("stop", %{}, id)
    %{state | walks: walks}
  end

  # About the game itself the wiki has the last word.
  defp discuss(question, tools) do
    answer = Talks.read(Model.ask(question.system, question.prompt, tools, temperature: 0.1))

    if (answer.lookup != [] or answer.way) && question.asker.pos do
      asked = %{
        question: question.text,
        lookups: answer.lookup,
        asker: question.asker,
        talk: question.talk,
        to: answer.way
      }

      known = Model.look_up(asked, tools)
      %{answer | reply: known || if(answer.reply != "", do: answer.reply, else: "Essa eu nao sei responder.")}
    else
      answer
    end
  end

  # Like a gift of the server's owner: into the bags, as much as the character can carry.
  defp give(name, items) do
    me = Body.look_in_bags(name)

    Enum.reduce_while(items, :ok, fn item, _ ->
      if item.quiver do
        count = item.count + Agents.Acts.count(me, item.id)
        Link.order("supply", %{id: me["id"], bag: [%{id: item.id, count: count, quiver: true}]})
        {:cont, :ok}
      else
        case Link.order("give", %{player: name, item: item.id, count: item.count}) do
          {:error, reason} when is_binary(reason) ->
            if reason =~ "does not fit: only 0 ", do: {:halt, :full}, else: {:cont, :ok}

          _ ->
            {:cont, :ok}
        end
      end
    end)
  end

  # ---- every few seconds

  defp watch(state) do
    %{id: id, name: name} = state.company.leader
    # Hears of its death, whoever plays it.
    if Registry.lookup(Agents.Names, name) != [], do: Body.follow(name)
    state = state |> review() |> gather() |> dress()
    if state.placed, do: work(%{state | placed: false}, :place, fn -> Link.order("where", %{id: id}) end), else: state
  end

  # Hunts on autopilot end at their level.
  defp review(%{company: %{plot: plot, leader: %{name: name}}} = state) when plot != nil do
    case Company.member(state.company, name) do
      %{me: %{"level" => level, "town" => town}} when level >= plot.until_level ->
        home = {name, town, Enum.map(Company.companions(state.company), & &1.name)}

        state
        |> stop(
          name,
          "The hunt on autopilot reached level #{level}. The party goes home to #{town}.",
          "Level #{level}! Hunt terminada, bora pra #{town}."
        )
        |> work(:home, fn -> go_home(home) end)

      %{me: %{"level" => level}} ->
        put_in(state.company.leader.level, level)

      _ ->
        state
    end
  end

  defp review(state), do: state

  # To the temple of the leader's town, companions included: nobody is left standing in a cave.
  defp go_home({name, town, companions}) do
    with {_, _, _} = temple <- Guide.temple(town),
         {:ok, _} <- Link.order("teleport", Map.put(Spot.json(temple), :player, name)) do
      leader = Body.see(name)["id"]
      for one <- companions, do: muster(one, leader, %{near: 6})
    else
      _ -> Body.note(name, :message, "Nobody could take the character home: walk it somewhere safe.")
    end
  end

  # After deaths, which show that the place is too hard, it does not go on.
  defp leader_died(state) do
    state = %{state | scattered: true}

    if state.company.plot do
      %{name: name, level: level} = state.company.leader
      Body.note(name, :routine_ended, "The hunt on autopilot stopped: you died at level #{level}.")
      state |> release() |> keep()
    else
      state
    end
  end

  # A leader who died comes back without a party, and the companions went on in the old one.
  defp gather(%{scattered: true} = state) do
    case Body.state(state.company.leader.name) do
      %{"hp" => hp, "id" => id} when hp > 0 ->
        names = for %{me: %{}, name: name} <- Company.companions(state.company), do: name

        work(%{state | scattered: false}, :gather, fn ->
          if Enum.all?(names, &match?({:ok, _}, muster(&1, id, %{near: 6}))), do: :ok, else: :again
        end)

      _ ->
        state
    end
  end

  defp gather(state), do: state

  # A death can cost companions what they wear, and with levels come better things.
  defp dress(state) do
    leader = state.company.leader.id

    for %{me: %{"hp" => hp, "level" => level}, name: name, role: role} <- Company.companions(state.company),
        hp > 0 and state.dressed[name] != outfit(role, level),
        reduce: state do
      state ->
        state
        |> dressed(name, role, level)
        |> work({:dress, name}, fn ->
          things = %{near: @dress_near, gear: Roster.gear(role, level), bag: Roster.supplies(role, level)}
          with {:ok, _} <- muster(name, leader, things), do: {:ok, Body.look_in_bags(name)}
        end)
    end
  end

  defp dressed(state, name, role, level), do: put_in(state.dressed[name], outfit(role, level))
  defp outfit(role, level), do: Roster.gear(role, level)

  defp bring_back(state, name, wait) do
    Process.send_after(self(), {:bring_back, name, wait}, @return)
    halt(state, name, false)
  end

  defp call_over(state, member) do
    leader = state.company.leader.id
    Task.Supervisor.start_child(Agents.Tasks, fn -> muster(member.name, leader, %{near: 6}) end)
  end

  # ---- the autopilot

  defp plan(me, {_, _, z} = at, radius) do
    hunt = Grounds.survey(at, radius)
    {x, y, floor} = here = Spot.at(me["pos"])
    there = floor == z and Agents.Hunting.Ground.steps(hunt.ground, {x, y}, {elem(at, 0), elem(at, 1)}) != :infinity
    gold = me["gold"] + me["bank"]

    cond do
      hunt.dens == [] -> {:error, :no_monsters}
      there or Guide.route(here, at, reach: 1, gold: gold, rope: true, shovel: true) != nil -> {:ok, hunt}
      true -> {:error, :no_way}
    end
  end

  # Full attack, and no steps of its own towards the target: whoever played this character
  # may have chosen otherwise, and the brain decides where everybody stands.
  defp take_in_hand(me), do: Link.send_order("modes", %{fight: 1, chase: false, secure: true}, me["id"])

  defp release(state), do: act(state, Company.hand_over(state.company))

  # Ends the autopilot and says why, to the agent and to the person.
  defp stop(state, name, why, said) do
    Body.note(name, :routine_ended, why)
    tell(state, said)
    state |> release() |> keep()
  end

  defp tell(state, text) do
    id = state.company.leader.id
    Task.Supervisor.start_child(Agents.Tasks, fn -> Link.order("tell", %{id: id, text: "[Party] " <> text}) end)
  end

  # ---- what a later life of the service has to know

  defp keep(state) do
    send(state.tools.keeper, {:keep, self(), snapshot(state)})
    state
  end

  defp snapshot(state) do
    %{leader: %{name: name, role: role}, plot: plot} = state.company
    hunt = plot && Map.take(plot, [:at, :radius, :until_level])
    %{name: name, role: role, people: state.people, hunt: hunt, agreement: Company.lasting(state.company)}
  end
end
