defmodule Edge.World do
  @moduledoc """
  Whether the world is there. It opens its port only once it is ready, and closes it
  moments after sending everybody home, so a connection tells. Nobody knocks while
  the game goes on: only after somebody was hung up on, and until it is back.
  """
  use GenServer
  require Logger

  @doubt 5_000
  @knock 250

  def start_link(options) do
    {name, options} = Keyword.pop(options, :name, __MODULE__)
    GenServer.start_link(__MODULE__, options, name: name)
  end

  def state(server \\ __MODULE__), do: GenServer.call(server, :state)

  @doc "The world closed a connection, or refused one: look at it now. Answers `:up` or `:away`."
  def look(server \\ __MODULE__), do: GenServer.call(server, :look)

  @doc "Waits until the world is `wanted`, or the time is over, and answers how it is."
  def wait(wanted, patience, server \\ __MODULE__) do
    GenServer.call(server, {:wait, wanted, patience}, patience + 5_000)
  end

  def connect(port) do
    :gen_tcp.connect(
      {127, 0, 0, 1},
      port,
      [:binary, active: false, nodelay: true, send_timeout: 15_000, send_timeout_close: true],
      2_000
    )
  end

  @impl true
  def init(options) do
    {:ok, knock(%{port: Keyword.fetch!(options, :port), state: :up, doubt: 0, waiting: %{}, timer: nil})}
  end

  @impl true
  def handle_call(:state, _, state), do: {:reply, state.state, state}

  def handle_call(:look, _, state) do
    state = knock(%{state | doubt: now() + @doubt})
    {:reply, state.state, state}
  end

  def handle_call({:wait, wanted, _}, _, %{state: wanted} = state), do: {:reply, wanted, state}

  def handle_call({:wait, wanted, patience}, from, state) do
    ref = make_ref()
    Process.send_after(self(), {:enough, ref}, patience)
    {:noreply, put_in(state.waiting[ref], {from, wanted})}
  end

  @impl true
  def handle_info(:knock, state), do: {:noreply, knock(%{state | timer: nil})}

  def handle_info({:enough, ref}, state) do
    {waiter, waiting} = Map.pop(state.waiting, ref)
    with {from, _} <- waiter, do: GenServer.reply(from, state.state)
    {:noreply, %{state | waiting: waiting}}
  end

  defp knock(state) do
    found =
      case connect(state.port) do
        {:ok, socket} -> :gen_tcp.close(socket) && :up
        {:error, _} -> :away
      end

    if found != state.state, do: Logger.info("the world is #{found}")

    {told, waiting} = Map.split_with(state.waiting, fn {_, {_, wanted}} -> wanted == found end)
    for {_, {from, _}} <- told, do: GenServer.reply(from, found)

    %{state | state: found, waiting: waiting} |> knock_later()
  end

  defp knock_later(state) do
    if state.timer, do: Process.cancel_timer(state.timer)
    again? = state.state == :away or state.doubt > now()
    %{state | timer: if(again?, do: Process.send_after(self(), :knock, @knock))}
  end

  defp now, do: System.monotonic_time(:millisecond)
end
