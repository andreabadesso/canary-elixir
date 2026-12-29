defmodule Agents.Audience do
  @moduledoc """
  Whoever looks on: tells the gateway, whose page has the live map, who plays here and
  what anybody standing around could notice. It answers with the companions it plays
  itself, whom nobody here talks to. Once the page is served from here, `Agents.Site.Stage`
  runs in the place of this process.
  """
  use GenServer
  alias Agents.{Body, Gateway}

  # Often only while somebody has the page open.
  @watched 500
  @alone 2_000
  @timeout 3_000
  @most_news 60

  def start_link(options), do: GenServer.start_link(__MODULE__, options, name: __MODULE__)

  @doc "News about a character: `:said`, `:level_up`, `:died` or `:thought`. Nothing that was told in private."
  def hear(name, type, text) when type in [:said, :level_up, :died, :thought] do
    # Only one of the two is there.
    for one <- [__MODULE__, Agents.Site.Stage], do: GenServer.cast(one, {:news, %{name: name, type: type, text: text}})
    :ok
  end

  @doc "Names in lower case of the characters that nobody here talks to."
  def companions, do: :persistent_term.get(__MODULE__, [])
  def keep_out(names), do: :persistent_term.put(__MODULE__, names)

  @impl true
  def init(options) do
    Process.send_after(self(), :tell, @alone)
    {:ok, Map.new(options) |> Map.put(:news, [])}
  end

  @impl true
  def handle_cast({:news, item}, state), do: {:noreply, %{state | news: Enum.take([item | state.news], @most_news)}}

  @impl true
  def handle_info(:tell, state) do
    players =
      for name <- state.names, [_] <- [Registry.lookup(Agents.Names, name)], seen = Body.portrait(name), do: seen

    body = %{key: state.key, count: state.count, players: players, feed: Enum.reverse(state.news)}

    watched? =
      with {:ok, %{"companions" => companions, "watched" => watched?}} <-
             Gateway.post(state.gateway <> "/audience", body, @timeout) do
        keep_out(companions)
        watched?
      else
        _ -> false
      end

    Process.send_after(self(), :tell, if(watched?, do: @watched, else: @alone))
    # What the gateway missed is not news any more.
    {:noreply, %{state | news: []}}
  end

  def handle_info(_, state), do: {:noreply, state}
end
