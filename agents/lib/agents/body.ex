defmodule Agents.Body do
  @moduledoc """
  One character in the world: knows where it is and what it sees, hears and carries,
  carries out orders and keeps itself alive between the decisions of whoever plays it.
  One process each, named after the character.
  """
  use GenServer
  alias Agents.{Audience, Clock, Guide, Link, Reflexes, Senses, Spot}

  @arrival 5_000
  @kept 600
  @look_in_bags 5_000
  # A brain that has said nothing for so long is not looking after the character.
  @minded 3_000
  # After this many failures in a row a passage counts as closed for a while.
  @stumbles 3
  @closed 30 * 60_000

  def start_link(options) do
    name = Keyword.fetch!(options, :name)
    GenServer.start_link(__MODULE__, name, name: via(name))
  end

  def child_spec(options), do: %{id: {__MODULE__, options[:name]}, start: {__MODULE__, :start_link, [options]}}

  @doc """
  What the world last said about the character, with `"carried"`, everything it has as
  `%{id: _, name: _, count: _}`, and with its `free` slots if it is the bag or the quiver,
  `"worn"`, the names of what it wears, `"quiver"`, how much is in the one it wears or
  nil, `"searched"`, whether its bags were looked into at all, `"trade"`, whether somebody
  opened one, `"deaths"`,
  how often it died, `"closed"`, the passages that let it through no more, and
  `"reflexes"`, those that were changed. Nil when it is not there.
  """
  def state(name), do: GenServer.call(via(name), :state)

  @doc "The same, for whoever has nothing left to do without the character: that process ends, too."
  def see(name), do: state(name) || exit({:shutdown, :gone})

  @doc "Brings the character into the world: `:ok` once it is seen there. A `companion` never drops what it wears."
  def enter(name, companion \\ false) do
    args = if companion, do: %{name: name, companion: true}, else: %{name: name}

    with nil <- state(name), {:ok, _} <- Link.order("spawn", args) do
      if state(name) || next_update(name, @arrival),
        do: :ok,
        else: {:error, "#{name} entered the world but cannot be sensed"}
    else
      %{} -> :ok
      {:error, _} = error -> error
    end
  end

  @doc "Takes it out of the world; by force, even in the middle of a fight."
  def leave(name, force \\ true), do: order(name, "despawn", %{force: force})

  def order(name, op, args \\ %{}) do
    case state(name) do
      nil -> {:error, "#{name} is not in the world"}
      %{"id" => id} -> Link.order(op, args, id)
    end
  end

  @doc "Looks into the bags now instead of within a few seconds, and answers like `see/1`."
  def look_in_bags(name) do
    with {:ok, inventory} <- order(name, "inventory"), do: GenServer.call(via(name), {:inventory, inventory})
    see(name)
  end

  # ---- what happens to it, each `%{seq: _, type: _, text: _, from: _}`

  @doc "The number of the last thing that happened."
  def last(name), do: GenServer.call(via(name), :last)

  @doc "What happened after that, oldest first."
  def since(name, seq), do: GenServer.call(via(name), {:since, seq})

  @doc "The first thing after `seq` that matches, or nil when there is none in time."
  def wait(name, seq, ms, match), do: GenServer.call(via(name), {:wait, seq, ms, match}, :infinity)

  @doc "True once the world has said more about it, nil when it did not in time."
  def next_update(name, ms \\ 1_500), do: GenServer.call(via(name), {:wait, :update, ms}, :infinity)

  @doc "What the last merchant offered since `forget_shop/1`, or nil."
  def shop(name), do: GenServer.call(via(name), :shop)
  def forget_shop(name), do: GenServer.call(via(name), :forget_shop)

  # ---- what it is doing

  @doc """
  The calling process walks it from now on, until it ends or calls `rest/1`: no hitting
  back meanwhile. When it ends by itself, the character stops; whoever kills it has to say so.
  """
  def walking(name), do: GenServer.call(via(name), :walking)
  def rest(name), do: GenServer.call(via(name), :rest)

  @doc "It could not get through the passage that begins there: true when that makes it count as closed."
  def stumbled(name, at), do: GenServer.call(via(name), {:stumbled, at})
  @doc "It got through."
  def passed(name, at), do: GenServer.cast(via(name), {:passed, at})

  @doc "What it is busy with, for spectators."
  def busy(name, what), do: GenServer.cast(via(name), {:busy, what})

  # ---- for whoever thinks about it all the time

  @doc """
  The calling process hears about the character from now on, until it ends:
  `{:body, name, state}` whenever the world says something about it, nil when it left, and
  `{:happened, name, event}` for whatever happens to it, `:died`, `:said` and `:level_up`
  included. Answers with the state now. With `raw: true` it gets `{:told, name, event}`,
  too, for every event as the world tells it, also those that mean nothing here, and
  `{:told, name, {:note, note}}` for what comes from `note/3`.
  """
  def follow(name, options \\ []), do: GenServer.call(via(name), {:follow, options[:raw] == true})

  @doc """
  Who keeps it alive: its own `:reflexes`, or the `:brain` of the calling process, which
  then heals, drinks and picks targets, and leaves it only its meals. A brain says so again
  with every round of orders: without that, or without the process if it follows the
  character, the reflexes come back.
  """
  def mind(name, who) when who in [:brain, :reflexes], do: GenServer.cast(via(name), {:mind, who, self()})

  @doc "Something the character learns from whoever plays along with it, not from the world."
  def note(name, type, text), do: GenServer.cast(via(name), {:note, %{type: type, text: text, from: nil}})

  @doc "Changes what it does by itself, see `Agents.Reflexes.rules/1`; an empty map goes back to the usual."
  def reflexes(name, changed), do: GenServer.call(via(name), {:reflexes, changed})

  @doc "What spectators may see, or nil."
  def portrait(name), do: GenServer.call(via(name), :portrait)

  defp via(name), do: {:via, Registry, {Agents.Names, name}}

  # ---- the process

  @impl true
  def init(name) do
    :ok = Link.own_character(name)
    now = Clock.now()

    {:ok,
     %{
       name: name,
       body: nil,
       bags: %{"carried" => [], "worn" => [], "quiver" => nil, "searched" => false},
       looked_at: now - @look_in_bags,
       looking: false,
       # Newest first.
       events: [],
       seq: 0,
       waiting: [],
       clocks: Reflexes.rested(now),
       walker: nil,
       # `%{monitor => pid}`
       followers: %{},
       # Those of them that hear the world's own words.
       raw: MapSet.new(),
       # The brain that plays it and until when, as `{pid, time}`.
       brain: nil,
       # By where the passage begins: how often in a row it failed, and until when to avoid it.
       stumbles: %{},
       shop: nil,
       trade: false,
       busy: nil,
       reflexes: %{},
       tally: %{kills: 0, deaths: 0, exp: nil}
     }}
  end

  @impl true
  def handle_call(:state, _, state), do: {:reply, seen(state), state}
  def handle_call(:last, _, state), do: {:reply, state.seq, state}
  def handle_call({:since, seq}, _, state), do: {:reply, after_seq(state, seq), state}
  def handle_call(:shop, _, state), do: {:reply, state.shop, state}
  def handle_call(:forget_shop, _, state), do: {:reply, :ok, %{state | shop: nil}}
  def handle_call(:portrait, _, state), do: {:reply, state.body && paint(state), state}
  def handle_call({:inventory, inventory}, _, state), do: {:reply, :ok, unpack(state, inventory)}
  def handle_call({:wait, :update, ms}, from, state), do: {:noreply, await(state, from, :update, ms)}

  def handle_call({:wait, seq, ms, match}, from, state) do
    case Enum.find(after_seq(state, seq), match) do
      nil -> {:noreply, await(state, from, match, ms)}
      event -> {:reply, event, state}
    end
  end

  def handle_call(:walking, {pid, _}, state), do: {:reply, :ok, %{stand(state) | walker: Process.monitor(pid)}}
  def handle_call(:rest, _, state), do: {:reply, :ok, stand(state)}

  def handle_call({:follow, raw?}, {pid, _}, state) do
    state = if raw?, do: update_in(state.raw, &MapSet.put(&1, pid)), else: state
    new = if pid in Map.values(state.followers), do: %{}, else: %{Process.monitor(pid) => pid}
    {:reply, seen(state), %{state | followers: Map.merge(state.followers, new)}}
  end

  def handle_call({:reflexes, changed}, _, state), do: {:reply, :ok, %{state | reflexes: changed}}

  def handle_call({:stumbled, at}, _, state) do
    {times, _} = Map.get(state.stumbles, at, {0, nil})

    cond do
      at in closed(state) -> {:reply, false, state}
      times + 1 < @stumbles -> {:reply, false, put_in(state.stumbles[at], {times + 1, nil})}
      true -> {:reply, true, put_in(state.stumbles[at], {0, Clock.now() + @closed})}
    end
  end

  @impl true
  def handle_cast({:busy, what}, state), do: {:noreply, %{state | busy: what}}

  def handle_cast({:note, event}, state) do
    tell_raw(state, {:note, event})
    {:noreply, live({:note, event}, state)}
  end

  def handle_cast({:mind, :brain, pid}, state), do: {:noreply, %{state | brain: {pid, Clock.now() + @minded}}}
  def handle_cast({:mind, :reflexes, _}, state), do: {:noreply, %{state | brain: nil}}
  def handle_cast({:passed, at}, state), do: {:noreply, %{state | stumbles: Map.delete(state.stumbles, at)}}
  def handle_cast({:inventory, {:ok, inventory}}, state), do: {:noreply, unpack(state, inventory)}
  def handle_cast({:inventory, _}, state), do: {:noreply, %{state | looking: false}}

  @impl true
  def handle_info({:state, body}, state) do
    if state.body && body["level"] > state.body["level"],
      do: announce(state, :level_up, "You advanced from level #{state.body["level"]} to #{body["level"]}.")

    tally = %{state.tally | exp: state.tally.exp || body["exp"]}
    state = look(%{state | body: body, tally: tally})
    tell(state, {:body, state.name, seen(state)})
    {:noreply, state |> react() |> answer(&(&1 == :update), true)}
  end

  def handle_info({:event, _}, %{body: nil} = state), do: {:noreply, state}

  def handle_info({:event, event}, state) do
    tell_raw(state, event)
    {:noreply, event |> Senses.read(state.body) |> Enum.reduce(state, &live/2)}
  end

  def handle_info(gone, state) when gone in [:gone, :offline] do
    if state.body, do: tell(state, {:body, state.name, nil})
    {:noreply, answer(%{state | body: nil, shop: nil, trade: false}, fn _ -> true end, nil)}
  end

  def handle_info({:enough, ref}, state), do: {:noreply, answer(state, &(&1 == ref), nil, 0)}

  def handle_info({:DOWN, ref, :process, _, reason}, %{walker: ref} = state) do
    if reason != :killed and state.body, do: Link.send_order("stop", %{}, state.body["id"])
    {:noreply, %{state | walker: nil}}
  end

  def handle_info({:DOWN, ref, :process, pid, _}, state) do
    brain = if match?({^pid, _}, state.brain), do: nil, else: state.brain
    {:noreply, %{state | followers: Map.delete(state.followers, ref), raw: MapSet.delete(state.raw, pid), brain: brain}}
  end

  def handle_info(_, state), do: {:noreply, state}

  # ---- what happens

  defp tell(state, news), do: for({_, pid} <- state.followers, do: send(pid, news))

  defp tell_raw(state, event), do: for(pid <- state.raw, do: send(pid, {:told, state.name, event}))

  defp announce(state, type, text) do
    Audience.hear(state.name, type, text)
    tell(state, {:happened, state.name, %{type: type, text: text, from: nil}})
  end

  defp live({:note, event}, state) do
    event = Map.put(event, :seq, state.seq + 1)
    events = Enum.take([event | state.events], @kept)
    tell(state, {:happened, state.name, event})
    answer(%{state | seq: event.seq, events: events}, &(is_function(&1) and &1.(event)), event)
  end

  defp live({:said, text}, state) do
    announce(state, :said, text)
    state
  end

  defp live(:died, state) do
    announce(state, :died, "You died and will wake up at your temple.")
    update_in(state.tally.deaths, &(&1 + 1))
  end

  defp live(:hit, state), do: put_in(state.clocks.hit, Clock.now())

  # There is something new in the bags: a look within a second.
  defp live(:killed, state) do
    state = update_in(state.tally.kills, &(&1 + 1))
    %{state | looked_at: min(state.looked_at, Clock.now() - @look_in_bags + 1_000)}
  end

  defp live({:shop, offers}, state), do: %{state | shop: offers}
  defp live(:trade, state), do: %{state | trade: true}
  defp live(:trade_closed, state), do: %{state | trade: false}

  defp after_seq(state, seq), do: state.events |> Enum.take_while(&(&1.seq > seq)) |> Enum.reverse()

  # ---- whoever waits, as `{ref, what, from}`; what is `:update` or a match for events

  defp await(state, from, what, ms) do
    ref = make_ref()
    Process.send_after(self(), {:enough, ref}, ms)
    %{state | waiting: [{ref, what, from} | state.waiting]}
  end

  defp answer(state, whom, reply, by \\ 1) do
    {those, waiting} = Enum.split_with(state.waiting, &whom.(elem(&1, by)))
    for {_, _, from} <- those, do: GenServer.reply(from, reply)
    %{state | waiting: waiting}
  end

  # ---- the body

  defp seen(%{body: nil}), do: nil

  defp seen(state) do
    state.body
    |> Map.merge(state.bags)
    |> Map.merge(%{"trade" => state.trade, "reflexes" => state.reflexes})
    |> Map.merge(%{"deaths" => state.tally.deaths, "closed" => closed(state)})
  end

  defp closed(state) do
    now = Clock.now()
    for {at, {_, until}} <- state.stumbles, until != nil and now < until, do: at
  end

  defp react(state) do
    now = Clock.now()

    doing =
      cond do
        match?({_, until} when now < until, state.brain) -> :brain
        state.walker -> :walking
        true -> :nothing
      end

    {orders, clocks} = Reflexes.react(seen(state), state.clocks, now, doing)
    for {op, args} <- orders, do: Link.send_order(op, args, state.body["id"])
    %{state | clocks: clocks}
  end

  defp look(state) do
    if state.looking or Clock.now() - state.looked_at < @look_in_bags do
      state
    else
      {me, id} = {self(), state.body["id"]}

      # Not from here: the answer comes through the world, which may be busy.
      Task.Supervisor.start_child(Agents.Tasks, fn ->
        GenServer.cast(me, {:inventory, Link.order("inventory", %{}, id)})
      end)

      %{state | looking: true}
    end
  end

  defp unpack(state, %{"equipment" => equipment}) do
    # The world writes an empty table as a list.
    equipment = if is_map(equipment), do: equipment, else: %{}
    worn = Map.values(equipment)

    bags = %{
      "carried" => Enum.flat_map(worn, &flat/1),
      "worn" => Enum.map(worn, &String.downcase(&1["name"])),
      "quiver" => loaded(equipment["right_hand"]),
      "searched" => true
    }

    %{state | bags: bags, looked_at: Clock.now(), looking: false}
  end

  defp loaded(%{"name" => name} = held) do
    if String.downcase(name) =~ "quiver", do: Enum.sum_by(held["items"] || [], & &1["count"])
  end

  defp loaded(nil), do: nil

  defp flat(%{"id" => id, "name" => name, "count" => count} = item) do
    one = %{id: id, name: String.downcase(name), count: count}
    inside = item["items"] || []
    # The world says how much goes into those it wears.
    one = if slots = item["capacity"], do: Map.put(one, :free, slots - length(inside)), else: one
    one = if inside != [], do: Map.put(one, :holds, length(inside)), else: one
    [one | Enum.flat_map(inside, &flat/1)]
  end

  defp stand(%{walker: nil} = state), do: state

  defp stand(state) do
    Process.demonitor(state.walker, [:flush])
    %{state | walker: nil}
  end

  defp paint(%{body: body, tally: tally} = state) do
    percent = fn part, whole -> round(part * 100 / max(1, whole)) end

    %{
      name: state.name,
      level: body["level"],
      vocation: body["vocation"],
      hp: percent.(body["hp"], body["maxHp"]),
      mana: percent.(body["mana"], body["maxMana"]),
      pos: body["pos"],
      where: Guide.describe(Spot.at(body["pos"])),
      target: Senses.creature(body, body["target"])["name"],
      routines: List.wrap(state.busy),
      kills: tally.kills,
      experienceGained: body["exp"] - tally.exp,
      deaths: tally.deaths,
      near: Enum.map(body["creatures"], &Map.take(&1, ["kind", "name", "x", "y", "z"]))
    }
  end
end
