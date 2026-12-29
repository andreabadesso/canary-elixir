defmodule Agents.Mcp.Soul do
  @moduledoc """
  The part of an agent's character that stays when its body leaves the world: keeps the
  diary, brings it back after a death or a restart of the world, lets one walk at a time
  move it, and tells tools that take long when something cannot wait. One process each,
  which follows the character's `Agents.Body` and begins again when that one falls.
  """
  use GenServer, restart: :transient, significant: true
  alias Agents.{Audience, Bodies, Body, Link}
  alias Agents.Mcp.{Diary, Signal}

  @urgent ["owner_message", "attacked_by_player", "died"]
  @respawn 4_000
  # Whoever left the world is forgotten, diary and all, after this long.
  @forgotten :timer.hours(1)

  @doc "`character` is `%{id: _, name: _, account: _}`."
  def start_link(character), do: GenServer.start_link(__MODULE__, character, name: via(character.name, character))

  @doc "The character with this name, however it is written, if it has a soul here."
  def find(name) do
    case Registry.lookup(Agents.Names, key(name)) do
      [{_, character}] -> character
      [] -> nil
    end
  end

  @doc "Whether it is meant to be in the world. Answers with what was meant before."
  def want(name, wanted?), do: GenServer.call(via(name), {:want, wanted?})
  def wanted?(name), do: GenServer.call(via(name), :wanted?)

  @doc "What a function of the diary answers."
  def read(name, fun), do: GenServer.call(via(name), {:read, fun})
  @doc "The same for one that answers `{reply, diary}`."
  def write(name, fun), do: GenServer.call(via(name), {:write, fun})
  def note(name, type, text, more \\ []), do: write(name, &{:ok, Diary.note(&1, type, text, more)})

  @doc "The first event after `seq` that matches, or nil: in time, or because the character left."
  def wait(name, seq, ms, match), do: GenServer.call(via(name), {:wait, seq, ms, match}, :infinity)

  @doc """
  The calling process gets `{:lived, events, body}` from now on, whenever something happens
  to the character or the world says something about it; the body is nil while it is not in
  the world. Answers with the body now and when it died, the latest first.
  """
  def follow(name), do: GenServer.call(via(name), :follow)

  # ---- one walk at a time: the last one that asks, once the one before it has ended

  @doc """
  `:ok`, or `:over` when another order came first. The turn ends with the calling process,
  too. `owner` is `"agent"`, who gets `{:taken, owner}` while a routine walks, or the name
  of a routine.
  """
  def take_turn(name, owner), do: GenServer.call(via(name), {:take_turn, owner}, :infinity)
  @doc "Whether the calling process may go on walking."
  def turn?(name), do: GenServer.call(via(name), :turn?)
  def end_turn(name), do: GenServer.call(via(name), :end_turn)
  @doc "Who walks the character, as `take_turn/2` was told, or nil."
  def walker(name), do: GenServer.call(via(name), :walker)
  @doc "Ends the walk there is, and those that wait for it."
  def stop_walk(name), do: GenServer.call(via(name), :stop_walk)

  # ---- what cannot wait

  @doc "Gives this signal when something urgent happens, until `unwatch/2`, which answers with the event."
  def watch(name, signal), do: GenServer.call(via(name), {:watch, signal})
  def unwatch(name, signal), do: GenServer.call(via(name), {:unwatch, signal})

  defp via(name, value \\ nil), do: {:via, Registry, {Agents.Names, key(name), value}}
  defp key(name), do: {:soul, String.downcase(name)}

  # ---- the process

  @impl true
  def init(%{name: name}) do
    :ok = Link.claim(name)
    # Others may need the same body: whoever leads a party has one already.
    :ok = Bodies.ensure(name)
    Body.follow(name, raw: true)
    [{body, _}] = Registry.lookup(Agents.Names, name)
    Process.monitor(body, tag: :fallen)
    :timer.send_interval(60_000, :look)

    {:ok,
     %{
       name: name,
       diary: Diary.new(),
       # Nil until it is known: after a restart of the service it may be there already.
       wanted: nil,
       here: false,
       gone_at: now(),
       waiting: [],
       watching: %{},
       walker: nil,
       next: nil,
       # `%{monitor => pid}`
       followers: %{}
     }}
  end

  @impl true
  def handle_call({:want, wanted?}, _, state),
    do: {:reply, state.wanted == true, %{state | wanted: wanted?, gone_at: now()}}

  def handle_call(:wanted?, _, state), do: {:reply, state.wanted == true, state}
  def handle_call({:read, fun}, _, state), do: {:reply, fun.(state.diary), state}

  def handle_call({:write, fun}, _, state) do
    {reply, diary} = fun.(state.diary)
    {:reply, reply, live(state, diary)}
  end

  def handle_call({:wait, seq, ms, match}, from, state) do
    case Enum.find(Diary.since(state.diary, seq), match) do
      nil ->
        ref = make_ref()
        Process.send_after(self(), {:enough, ref}, ms)
        {:noreply, %{state | waiting: [{ref, match, from} | state.waiting]}}

      event ->
        {:reply, event, state}
    end
  end

  def handle_call(:follow, {pid, _}, state) do
    now = {if(state.here, do: state.diary.body), state.diary.deaths}
    {:reply, now, put_in(state.followers[Process.monitor(pid)], pid)}
  end

  def handle_call({:take_turn, owner}, {pid, _}, %{walker: nil} = state),
    do: {:reply, :ok, %{state | walker: turn(pid, owner)}}

  def handle_call({:take_turn, "agent"}, _, %{walker: %{owner: owner}} = state) when owner != "agent",
    do: {:reply, {:taken, owner}, state}

  def handle_call({:take_turn, owner}, from, state) do
    if state.next, do: GenServer.reply(elem(state.next, 0), :over)
    {:noreply, %{state | walker: %{state.walker | over: true}, next: {from, owner}}}
  end

  def handle_call(:turn?, {pid, _}, state), do: {:reply, match?(%{pid: ^pid, over: false}, state.walker), state}

  def handle_call(:walker, _, state), do: {:reply, state.walker && state.walker.owner, state}

  def handle_call(:end_turn, {pid, _}, state) do
    {:reply, :ok, if(match?(%{pid: ^pid}, state.walker), do: next_turn(state), else: state)}
  end

  def handle_call(:stop_walk, _, state) do
    if state.next, do: GenServer.reply(elem(state.next, 0), :over)
    {:reply, :ok, %{state | walker: state.walker && %{state.walker | over: true}, next: nil}}
  end

  def handle_call({:watch, signal}, _, state), do: {:reply, :ok, put_in(state.watching[signal], nil)}

  def handle_call({:unwatch, signal}, _, state) do
    {event, watching} = Map.pop(state.watching, signal)
    {:reply, event, %{state | watching: watching}}
  end

  @impl true
  def handle_info({:body, _, %{} = body}, state) do
    # Whoever is in the world without having been sent there was there before this process.
    back? = not state.here
    state = %{state | here: true, wanted: if(state.wanted == nil, do: true, else: state.wanted)}
    state = live(state, Diary.see(state.diary, body))
    # It may be just as it was when it left, which is no change to tell of.
    if back?, do: tell_followers(state, [])
    {:noreply, state}
  end

  # The diary keeps more than the body makes of it, see `Agents.Mcp.Diary`.
  def handle_info({:told, _, event}, state), do: {:noreply, live(state, Diary.hear(state.diary, event))}

  def handle_info({:body, _, nil}, state) do
    was_here = state.here
    state = %{state | here: false, gone_at: now()}
    tell_followers(state, [])

    if was_here and state.wanted do
      Process.send_after(self(), :bring_back, @respawn)
      {:noreply, state |> live(Diary.lost(state.diary)) |> nobody_waits()}
    else
      {:noreply, nobody_waits(state)}
    end
  end

  # Keeps trying: the world may be restarting.
  def handle_info(:bring_back, %{here: false, wanted: true, name: name} = state) do
    me = self()

    Task.Supervisor.start_child(Agents.Tasks, fn ->
      if Body.enter(name) == :ok, do: send(me, :back), else: Process.send_after(me, :bring_back, 5 * @respawn)
    end)

    {:noreply, state}
  end

  def handle_info(:back, %{here: true} = state), do: {:noreply, live(state, Diary.back(state.diary, state.diary.body))}

  def handle_info(:look, state) do
    if !state.here and !state.wanted and now() - state.gone_at > @forgotten,
      do: {:stop, :normal, state},
      else: {:noreply, state}
  end

  def handle_info({:enough, ref}, state) do
    {over, waiting} = Enum.split_with(state.waiting, &(elem(&1, 0) == ref))
    for {_, _, from} <- over, do: GenServer.reply(from, nil)
    {:noreply, %{state | waiting: waiting}}
  end

  def handle_info({:fallen, _, :process, _, reason}, state), do: {:stop, {:body_fell, reason}, state}

  def handle_info({:DOWN, ref, :process, _, _}, %{walker: %{ref: ref}} = state), do: {:noreply, next_turn(state)}

  def handle_info({:DOWN, ref, :process, _, _}, state),
    do: {:noreply, %{state | followers: Map.delete(state.followers, ref)}}

  def handle_info(_, state), do: {:noreply, state}

  # ---- news for whoever waits or watches

  defp live(state, diary) do
    news = Diary.since(diary, state.diary.seq)
    seen? = diary.body != state.diary.body
    state = %{state | diary: diary}
    if seen? or news != [], do: tell_followers(state, news)
    Enum.reduce(news, state, &tell/2)
  end

  defp tell_followers(state, news) do
    for {_, pid} <- state.followers, do: send(pid, {:lived, news, if(state.here, do: state.diary.body)})
  end

  defp tell(event, state) do
    # What else spectators may know they have from the body.
    if event.type == "thought", do: Audience.hear(state.name, :thought, event.text)
    {those, waiting} = Enum.split_with(state.waiting, fn {_, match, _} -> match.(event) end)
    for {_, _, from} <- those, do: GenServer.reply(from, event)

    %{
      state
      | waiting: waiting,
        watching: if(event.type in @urgent, do: alarm(state.watching, event), else: state.watching)
    }
  end

  defp alarm(watching, event) do
    Map.new(watching, fn {signal, first} ->
      Signal.give(signal, :urgent)
      {signal, first || event}
    end)
  end

  defp nobody_waits(state) do
    for {_, _, from} <- state.waiting, do: GenServer.reply(from, nil)
    %{state | waiting: []}
  end

  # ---- turns

  defp turn(pid, owner), do: %{pid: pid, owner: owner, ref: Process.monitor(pid), over: false}

  defp next_turn(state) do
    Process.demonitor(state.walker.ref, [:flush])

    if state.next do
      {{pid, _} = from, owner} = state.next
      GenServer.reply(from, :ok)
      %{state | walker: turn(pid, owner), next: nil}
    else
      %{state | walker: nil}
    end
  end

  defp now, do: System.monotonic_time(:millisecond)
end
