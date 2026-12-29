defmodule Agents.Site.Stage do
  @moduledoc """
  What the live map of the website shows: every character played here, and what anybody
  standing around could notice, which `Agents.Audience.hear/3` tells it. It draws the
  picture once for all who watch, and none while nobody does.
  """
  use GenServer
  require Logger
  alias Agents.{Audience, Body, Cast, Friar, Link}
  alias Agents.Mcp.{Diary, Routines, Soul, Text}

  @picture 500
  # So many news are kept, and so many does somebody get who begins to watch.
  @kept 200
  @shown 60
  @thought :timer.minutes(15)

  @doc "`companions` are those whom the characters who talk do not talk to."
  def start_link(options), do: GenServer.start_link(__MODULE__, options, name: __MODULE__)

  @doc """
  The calling process gets `{:stage, :world, picture}` twice a second and
  `{:stage, :feed, news}` with everything new, both as JSON, until `leave/0` or its end.
  Answers with the last news.
  """
  def watch, do: GenServer.call(__MODULE__, :watch)
  def leave, do: GenServer.call(__MODULE__, :leave)

  @doc "The world as it is now, as JSON. The friar and his like come first."
  def picture do
    known = [Friar.name() | Cast.names()]
    names = Registry.select(Agents.Names, [{{:"$1", :_, :_}, [{:is_binary, :"$1"}], [:"$1"]}])
    names = Enum.sort_by(names, &{Enum.find_index(known, fn name -> name == &1 end) || length(known), &1})
    Text.encode(worldOnline: Link.online?(), agents: for(name <- names, seen = portrait(name), do: seen))
  end

  # Whoever is played by an agent has a diary that knows more. It may be gone while it is asked.
  defp portrait(name) do
    with %{} = seen <- Body.portrait(name) do
      if Soul.find(name), do: Map.merge(seen, played(name)), else: seen
    end
  rescue
    # One character must not take away the picture of the others, and this process everything after it.
    error ->
      Logger.error("[site] no picture of #{name}: #{Exception.message(error)}")
      nil
  catch
    :exit, _ -> nil
  end

  defp played(name) do
    {session, thought} = Soul.read(name, &{Diary.session(&1), &1.thought})

    %{
      thought: if(thought && now() - thought.at < @thought, do: thought.text),
      routines: for(run <- Routines.running(name), do: run.name),
      kills: session[:kills] |> Map.values() |> Enum.sum(),
      experienceGained: session[:experienceGained],
      deaths: session[:deaths]
    }
  end

  # ---- the process

  @impl true
  def init(options) do
    Audience.keep_out(options[:companions] || [])
    # Newest first. `watching` is `%{pid => monitor}`.
    {:ok, %{news: [], watching: %{}, drawing: false}}
  end

  @impl true
  def handle_call(:watch, {pid, _}, state) do
    state = put_in(state.watching[pid], state.watching[pid] || Process.monitor(pid))
    {:reply, state.news |> Enum.take(@shown) |> Enum.reverse() |> Text.encode(), draw_later(state)}
  end

  def handle_call(:leave, {pid, _}, state) do
    {ref, watching} = Map.pop(state.watching, pid)
    if ref, do: Process.demonitor(ref, [:flush])
    {:reply, :ok, %{state | watching: watching}}
  end

  @impl true
  def handle_cast({:news, item}, state) do
    # The page takes only what is newer than the last it has.
    last = with [%{at: at} | _] <- state.news, do: at, else: (_ -> 0)
    item = Map.put(item, :at, max(now(), last + 1))
    tell(state, :feed, Text.encode([item]))
    {:noreply, %{state | news: Enum.take([item | state.news], @kept)}}
  end

  @impl true
  def handle_info(:draw, state) do
    if state.watching != %{}, do: tell(state, :world, picture())
    {:noreply, draw_later(%{state | drawing: false})}
  end

  def handle_info({:DOWN, _, :process, pid, _}, state),
    do: {:noreply, %{state | watching: Map.delete(state.watching, pid)}}

  def handle_info(_, state), do: {:noreply, state}

  defp tell(state, what, json), do: for({pid, _} <- state.watching, do: send(pid, {:stage, what, json}))

  defp draw_later(%{watching: watching, drawing: drawing} = state) when drawing or watching == %{}, do: state

  defp draw_later(state) do
    Process.send_after(self(), :draw, @picture)
    %{state | drawing: true}
  end

  defp now, do: System.os_time(:millisecond)
end
