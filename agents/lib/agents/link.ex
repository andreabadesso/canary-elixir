defmodule Agents.Link do
  @moduledoc """
  Between the world and those who play its characters. Whatever belongs to a
  character or a call somebody here owns goes to that process; the rest goes on to
  the TypeScript gateway as it came, one packet after the other, and its orders go
  back to the world with ours. The world never waits long for the gateway, and
  notices nothing when the gateway is away.

  With `gateway: nil` there is none, and nothing waits for it: the world only waits for
  those who decide here.
  """
  use GenServer
  require Logger
  alias Agents.{Gateway, Packet}

  # How long the world's request is held for the gateway's orders. When the gateway takes
  # longer, they go with a later request.
  @hold 250
  # And for those who decide here; it takes them one or two.
  @think 25
  @order_timeout 8_000
  @world_silence 15_000
  @gateway_timeout 15_000
  @retry 2_000
  # Without a gateway: when what waits for it is old news and players hear that nobody
  # answers, and when its characters stop standing around. The same times the world uses
  # for the bridge itself.
  @news_wait 6_000
  @orphan_after 60_000
  # An answer to an order takes the world a moment, or never comes.
  @stale_for 10_000

  def start_link(options), do: GenServer.start_link(__MODULE__, options, name: __MODULE__)

  @doc "Whether the world has said something lately."
  def online?, do: GenServer.call(__MODULE__, :online?)

  @doc "A packet of the world; answers with the orders to carry out."
  def receive_packet(packet, patience), do: GenServer.call(__MODULE__, {:packet, packet}, patience)

  @doc """
  The calling process plays this character from now on. It receives `{:state, map}`,
  `{:event, map}`, `:gone` and `:offline`.
  """
  def own_character(name), do: GenServer.call(__MODULE__, {:own, {:character, String.downcase(name)}})

  @doc "The gateway never hears of this character again, whether somebody plays it at the moment or not."
  def claim(name), do: GenServer.call(__MODULE__, {:claim, String.downcase(name)})
  def release(name), do: GenServer.cast(__MODULE__, {:release, String.downcase(name)})

  @doc """
  For a process that decides for characters every time the world describes them. After the
  states of a round it receives `{:round, number, names}`, and the world waits a moment for
  `thought/1`: what is ordered until then goes back in the same answer and not in the next.
  """
  def think, do: GenServer.call(__MODULE__, :think)
  def thought(number), do: GenServer.cast(__MODULE__, {:thought, number, self()})

  @doc "An order whose answer nobody waits for."
  def send_order(op, args, player), do: GenServer.cast(__MODULE__, {:order, op, args, player})

  @doc "The calling process receives `{:call, map}` for what players ask with this name."
  def own_call(op), do: GenServer.call(__MODULE__, {:own, {:call, op}})

  @doc "An order to the world, or to one character in it: `{:ok, data}` or `{:error, reason}`."
  def order(op, args \\ %{}, player \\ nil), do: GenServer.call(__MODULE__, {:order, op, args, player}, :infinity)

  # ---- state

  @impl true
  def init(options) do
    :timer.send_interval(1_000, :look)

    {:ok,
     %{
       key: Keyword.fetch!(options, :key),
       url: with(gateway when gateway != nil <- Keyword.fetch!(options, :gateway), do: gateway <> "/bridge"),
       # Orders of an earlier life of this process may still be answered: the names differ.
       life: Base.encode16(:crypto.strong_rand_bytes(4), case: :lower) <> "-",
       next: 1,
       owners: %{},
       # Characters of this service, in lower case. The gateway never hears of them, not even
       # while the process that plays one is starting again: it would begin to play it, too.
       names: options |> Keyword.get(:names, []) |> MapSet.new(&String.downcase/1),
       watched: %{},
       ids: %{},
       # The world's requests that were not answered yet, oldest first: {number, from}.
       held: :queue.new(),
       # Up to which of them the gateway has had its say.
       said: 0,
       # Those who decide in every round, as `%{pid => monitor}`, and who still does in which.
       minds: %{},
       thinking: nil,
       number: 0,
       # The first packet of the world as it is now.
       since: 0,
       world_at: nil,
       orders: [],
       pending: %{},
       # The gateway: what waits for it, what is on the way to it, and what it said.
       outbox: [],
       sending: nil,
       sent: nil,
       away_since: nil,
       retry_at: 0,
       commands: [],
       asked: MapSet.new(),
       stale: MapSet.new(),
       others: MapSet.new(),
       # Without a gateway: characters in the world that nobody plays, and since when.
       strays: %{}
     }}
  end

  @impl true
  def handle_call({:packet, packet}, from, state) do
    state = %{state | world_at: now(), number: state.number + 1}
    state = if packet["hello"], do: world_restarted(state), else: state
    {rest, state} = keep_ours(packet, state)

    state =
      if state.url,
        do: send_next(%{state | outbox: Packet.add(state.outbox, {state.number, rest})}),
        else: without_gateway(state, rest)

    if state.sending do
      Process.send_after(self(), {:enough, state.number}, @hold)
      {:noreply, %{state | held: :queue.in({state.number, from}, state.held)}}
    else
      {:noreply, answer(%{state | held: :queue.in({state.number, from}, state.held)}, state.number)}
    end
  end

  def handle_call(:online?, _, state), do: {:reply, connected?(state), state}

  def handle_call(:think, {pid, _}, state),
    do: {:reply, :ok, update_in(state.minds, &Map.put_new_lazy(&1, pid, fn -> Process.monitor(pid) end))}

  def handle_call({:own, what}, {pid, _}, state) do
    {:reply, :ok,
     %{
       state
       | owners: Map.put(state.owners, what, pid),
         watched: Map.put(state.watched, Process.monitor(pid), {what, pid})
     }}
  end

  def handle_call({:claim, name}, _, state), do: {:reply, :ok, %{state | names: MapSet.put(state.names, name)}}

  def handle_call({:order, op, args, player}, from, state) do
    if connected?(state) do
      id = state.life <> Integer.to_string(state.next)
      timer = Process.send_after(self(), {:unanswered, id, op}, @order_timeout)
      command = %{id: id, op: op, args: args}
      command = if player, do: Map.put(command, :player, player), else: command

      {:noreply,
       %{
         state
         | next: state.next + 1,
           orders: [command | state.orders],
           pending: Map.put(state.pending, id, {from, timer})
       }}
    else
      {:reply, {:error, "the game world is offline"}, state}
    end
  end

  @impl true
  def handle_cast({:thought, number, pid}, state), do: {:noreply, thought(state, number, pid)}

  def handle_cast({:order, op, args, player}, state) do
    orders =
      if connected?(state), do: [%{id: "", op: op, args: args, player: player} | state.orders], else: state.orders

    {:noreply, %{state | orders: orders}}
  end

  def handle_cast({:release, name}, state), do: {:noreply, %{state | names: MapSet.delete(state.names, name)}}

  # ---- answers of the gateway

  @impl true
  def handle_info({ref, answer}, %{sending: {ref, number}} = state) do
    Process.demonitor(ref, [:flush])
    {:noreply, %{state | sending: nil} |> gateway_said(answer, number) |> send_next()}
  end

  def handle_info({:DOWN, ref, :process, _, reason}, %{sending: {ref, number}} = state) do
    {:noreply, %{state | sending: nil} |> gateway_said({:lost, inspect(reason)}, number)}
  end

  def handle_info({:DOWN, ref, :process, _, _}, state) when is_map_key(state.watched, ref) do
    {{what, pid}, watched} = Map.pop!(state.watched, ref)
    owners = if state.owners[what] == pid, do: Map.delete(state.owners, what), else: state.owners
    {:noreply, %{state | watched: watched, owners: owners}}
  end

  def handle_info({:forget, ids}, state), do: {:noreply, %{state | stale: MapSet.difference(state.stale, ids)}}

  def handle_info({:enough, number}, state), do: {:noreply, answer(state, number)}

  def handle_info({:thought_enough, number}, %{thinking: {number, _}} = state),
    do: {:noreply, answer(%{state | thinking: nil})}

  def handle_info({:thought_enough, _}, state), do: {:noreply, state}

  def handle_info({:DOWN, ref, :process, pid, _}, %{minds: minds} = state) when :erlang.map_get(pid, minds) == ref do
    number = with {number, _} <- state.thinking, do: number
    {:noreply, thought(%{state | minds: Map.delete(minds, pid)}, number, pid)}
  end

  def handle_info({:unanswered, id, op}, state) do
    {:noreply, settle(state, id, {:error, "the game did not answer \"#{op}\" in time"})}
  end

  def handle_info(:look, state) do
    state = if state.world_at && not connected?(state), do: world_offline(state), else: state
    {:noreply, if(state.url, do: state |> send_next() |> care_for_the_gateways(), else: send_home(state))}
  end

  def handle_info(_, state), do: {:noreply, state}

  # ---- the world's side

  defp keep_ours(packet, state) do
    {states, their_states} = split(packet["states"], &owner(state, &1["name"]))
    ids = Map.new(states, fn {_, body} -> {body["id"], body["name"]} end)
    state = %{state | ids: Map.merge(state.ids, ids)}

    {events, their_events} = split(packet["events"], &owner(state, &1["name"]))
    {gone, their_gone} = split(packet["gone"], &owner(state, state.ids[&1]))
    {calls, their_calls} = split(packet["calls"], &state.owners[{:call, &1["op"]}])
    {ours, their_results} = Enum.split_with(packet["results"] || [], &is_binary(&1["id"]))

    for {pid, body} <- states, is_pid(pid), do: send(pid, {:state, body})
    for {pid, event} <- events, is_pid(pid), do: send(pid, {:event, event})
    state = ask_minds(state, for({pid, body} <- states, is_pid(pid), do: body["name"]))
    state = Enum.reduce(ours, state, &settle(&2, &1["id"], result(&1)))
    for {pid, _} <- gone, is_pid(pid), do: send(pid, :gone)
    for {pid, call} <- calls, do: send(pid, {:call, call})
    # Whoever came back with the same id says so in the next state.
    state = %{state | ids: Map.drop(state.ids, Enum.map(gone, &elem(&1, 1)))}

    # An answer to an order of the gateway's last life would pass for one of this life.
    {old, their_results} = Enum.split_with(their_results, &MapSet.member?(state.stale, &1["id"]))
    asked = Enum.reduce(their_results, state.asked, &MapSet.delete(&2, &1["id"]))
    stale = Enum.reduce(old, state.stale, &MapSet.delete(&2, &1["id"]))
    others = if their_states, do: MapSet.new(their_states, & &1["id"]), else: state.others

    rest = %{"key" => state.key, "events" => their_events || [], "results" => their_results, "gone" => their_gone || []}

    rest =
      for {name, value} <- [{"states", their_states}, {"calls", their_calls}, {"hello", packet["hello"]}],
          value,
          into: rest,
          do: {name, value}

    {rest, %{state | asked: asked, stale: stale, others: others}}
  end

  defp owner(_, nil), do: nil

  defp owner(state, name) do
    name = String.downcase(name)
    state.owners[{:character, name}] || if name in state.names, do: :nobody
  end

  # Those with an owner as {owner, item}, and the others; nil stays nil.
  defp split(nil, _), do: {[], nil}

  defp split(items, owner) do
    {ours, theirs} = items |> Enum.map(&{owner.(&1), &1}) |> Enum.split_with(&elem(&1, 0))
    {ours, Enum.map(theirs, &elem(&1, 1))}
  end

  defp result(%{"ok" => true} = result), do: {:ok, result["data"]}
  defp result(result), do: {:error, result["error"] || "not possible"}

  defp settle(state, id, answer) do
    case Map.pop(state.pending, id) do
      {{from, timer}, pending} ->
        Process.cancel_timer(timer)
        GenServer.reply(from, answer)
        %{state | pending: pending}

      {nil, _} ->
        state
    end
  end

  defp connected?(state), do: state.world_at != nil and now() - state.world_at < @world_silence

  defp world_restarted(state) do
    Logger.info("the world is here")
    fail_all(state, "the game world restarted")
  end

  defp world_offline(state) do
    Logger.info("the world is away")
    %{fail_all(state, "the game world went offline") | world_at: nil}
  end

  # The orders of both sides were for a world that is no more; the gateway forgets its own by itself.
  defp fail_all(state, reason) do
    for {{:character, _}, pid} <- state.owners, do: send(pid, :offline)
    state = Enum.reduce(Map.keys(state.pending), state, &settle(&2, &1, {:error, reason}))

    %{
      state
      | since: state.number,
        orders: [],
        commands: [],
        ids: %{},
        others: MapSet.new(),
        strays: %{},
        asked: MapSet.new(),
        stale: MapSet.new()
    }
  end

  # The oldest requests up to this number are over: the first takes what there is to do.
  defp answer(state, number), do: answer(%{state | said: max(state.said, number)})

  defp answer(%{said: said} = state) do
    case :queue.peek(state.held) do
      {:value, {held, _}} when elem(state.thinking, 0) == held ->
        state

      {:value, {held, from}} when held <= said ->
        {commands, state} = take_commands(state)
        GenServer.reply(from, commands)
        answer(%{state | held: :queue.drop(state.held)})

      _ ->
        state
    end
  end

  defp ask_minds(%{minds: minds} = state, names) when names != [] and minds != %{} do
    for {pid, _} <- minds, do: send(pid, {:round, state.number, names})
    Process.send_after(self(), {:thought_enough, state.number}, @think)
    %{state | thinking: {state.number, minds |> Map.keys() |> MapSet.new()}}
  end

  defp ask_minds(state, _), do: state

  defp thought(%{thinking: {number, minds}} = state, number, pid) do
    minds = MapSet.delete(minds, pid)
    if MapSet.size(minds) == 0, do: answer(%{state | thinking: nil}), else: %{state | thinking: {number, minds}}
  end

  defp thought(state, _, _), do: state

  defp take_commands(state) do
    asked = Enum.reduce(state.commands, state.asked, &MapSet.put(&2, &1["id"]))
    {state.commands ++ Enum.reverse(state.orders), %{state | commands: [], orders: [], asked: asked}}
  end

  # ---- the gateway's side

  defp send_next(%{sending: nil, outbox: [{number, packet} | rest], world_at: at} = state) when at != nil do
    if state.away_since == nil or now() >= state.retry_at do
      url = state.url
      %{ref: ref} = Task.Supervisor.async_nolink(Agents.Tasks, fn -> Gateway.post(url, packet, @gateway_timeout) end)
      %{state | sending: {ref, number}, sent: packet, outbox: rest}
    else
      state
    end
  end

  defp send_next(state), do: state

  defp gateway_said(state, {:ok, reply}, number) do
    if state.away_since, do: Logger.info("the gateway is back")
    state = if reply["hello"], do: gateway_restarted(state), else: state
    # What it wanted from a world that has restarted since is not for the new one.
    commands = if number >= state.since, do: reply["commands"] || [], else: []
    state = %{state | away_since: nil, commands: state.commands ++ commands}
    # Orders that came too late for their own request go with the oldest one there is.
    number =
      if state.commands != [] and not :queue.is_empty(state.held),
        do: max(number, state.held |> :queue.get() |> elem(0)),
        else: number

    answer(state, number)
  end

  # Nobody read the packet, so it can go again. Any other failure may have come after
  # it was read, and an event heard twice is worse than one missed.
  defp gateway_said(state, :nobody, number),
    do: gateway_away(%{state | outbox: Packet.back(state.outbox, {number, state.sent})}, "nobody answers", number)

  defp gateway_said(state, {:lost, why}, number), do: gateway_away(state, why, number)

  defp gateway_away(state, why, number) do
    unless state.away_since, do: Logger.warning("the gateway is away: #{why}")
    held = if :queue.is_empty(state.held), do: number, else: state.held |> :queue.get_r() |> elem(0)
    answer(%{state | away_since: state.away_since || now(), retry_at: now() + @retry}, held)
  end

  # A new gateway counts its orders from one again, and knows nothing of the old ones.
  defp gateway_restarted(state) do
    Logger.info("a new gateway")
    Process.send_after(self(), {:forget, state.asked}, @stale_for)

    %{
      state
      | stale: MapSet.union(state.stale, state.asked),
        asked: MapSet.new(),
        commands: [],
        outbox: Packet.without_results(state.outbox)
    }
  end

  defp care_for_the_gateways(%{away_since: nil} = state), do: state

  defp care_for_the_gateways(state) do
    away = now() - state.away_since
    {calls, outbox} = if away > @news_wait, do: Packet.drop_news(state.outbox), else: {[], state.outbox}

    home = if away > @orphan_after and rem(div(away, 1_000), 5) == 0, do: home(state.others), else: []
    %{state | outbox: outbox, orders: Enum.reverse(sorry(calls) ++ home) ++ state.orders}
  end

  defp sorry(calls) do
    for %{"id" => id} <- calls,
        do: %{
          id: "",
          op: "tell",
          args: %{id: id, text: "[Party] Os companheiros estão fora do ar agora. Tente de novo daqui a pouco."}
        }
  end

  defp home(ids) do
    for id <- ids,
        {op, args} <- [stop: %{}, despawn: %{force: false}],
        do: %{id: "", player: id, op: op, args: args}
  end

  # ---- without a gateway

  # Nobody else is there to answer whoever calls while the parties are starting again.
  defp without_gateway(state, rest) do
    now = now()
    strays = if rest["states"], do: Map.new(state.others, &{&1, Map.get(state.strays, &1, now)}), else: state.strays
    %{state | strays: strays, orders: Enum.reverse(sorry(rest["calls"] || [])) ++ state.orders}
  end

  # Those the gateway played last, when nobody takes them over. Told again after a while:
  # one who fights has to stay.
  defp send_home(state) do
    now = now()
    lost = for {id, since} <- state.strays, now - since > @orphan_after, do: id
    strays = Enum.reduce(lost, state.strays, &Map.put(&2, &1, now - @orphan_after + 5_000))
    %{state | strays: strays, orders: Enum.reverse(home(lost)) ++ state.orders}
  end

  defp now, do: System.monotonic_time(:millisecond)
end
