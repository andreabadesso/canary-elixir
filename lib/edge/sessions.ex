defmodule Edge.Sessions do
  @moduledoc """
  Who has shown a password. The page keeps a random session, which means nothing
  outside this process: it lives while a game uses it and an hour more, and a new
  password ends it. What the world gets is a ticket for one entrance.
  """
  use GenServer
  alias Edge.Accounts

  @idle :timer.hours(1)
  @per_account 5
  @ticket_seconds 30

  def start_link(options), do: GenServer.start_link(__MODULE__, options, name: __MODULE__)

  def new(account_id, stored_password) do
    session = random()
    GenServer.call(__MODULE__, {:new, digest(session), account_id, digest(stored_password)})
    session
  end

  @doc "The ticket for one entrance, or `:unknown`. The calling process counts as using the session."
  def ticket(session) do
    with {:ok, account_id, password} <- GenServer.call(__MODULE__, {:use, digest(session)}),
         stored when is_binary(stored) <- Accounts.password(account_id),
         ^password <- digest(stored) do
      ticket = random()
      Accounts.admit(ticket, account_id, @ticket_seconds)
      {:ok, ticket}
    else
      _ -> :unknown
    end
  end

  # 43 letters, for sessions and tickets alike: one takes the place of the other in a packet.
  def random, do: Base.url_encode64(:crypto.strong_rand_bytes(32), padding: false)

  defp digest(text), do: :crypto.hash(:sha256, text)

  @impl true
  def init(options) do
    :timer.send_interval(:timer.minutes(1), :sweep)
    {:ok, %{idle: Keyword.get(options, :idle, @idle), sessions: %{}, users: %{}}}
  end

  @impl true
  def handle_call({:new, id, account, password}, _, state) do
    session = %{account: account, password: password, users: 0, at: now()}
    {:reply, :ok, put_in(state.sessions[id], session) |> keep_newest(account)}
  end

  def handle_call({:use, id}, {pid, _}, state) do
    case sweep(state).sessions do
      %{^id => session} ->
        ref = Process.monitor(pid)
        state = put_in(state.sessions[id], %{session | users: session.users + 1, at: now()})
        {:reply, {:ok, session.account, session.password}, put_in(state.users[ref], id)}

      _ ->
        {:reply, :unknown, state}
    end
  end

  @impl true
  def handle_info({:DOWN, ref, :process, _, _}, state) do
    {id, users} = Map.pop(state.users, ref)
    state = %{state | users: users}

    case state.sessions do
      %{^id => session} -> {:noreply, put_in(state.sessions[id], %{session | users: session.users - 1, at: now()})}
      _ -> {:noreply, state}
    end
  end

  def handle_info(:sweep, state) do
    Task.Supervisor.start_child(Edge.Tasks, &Accounts.forget_old/0)
    {:noreply, sweep(state)}
  end

  defp sweep(state) do
    oldest = now() - state.idle
    %{state | sessions: Map.filter(state.sessions, fn {_, session} -> session.users > 0 or session.at > oldest end)}
  end

  defp keep_newest(state, account) do
    idle = for {id, %{account: ^account, users: 0, at: at}} <- state.sessions, do: {at, id}
    old = idle |> Enum.sort(:desc) |> Enum.drop(@per_account) |> Enum.map(&elem(&1, 1))
    %{state | sessions: Map.drop(state.sessions, old)}
  end

  defp now, do: System.monotonic_time(:millisecond)
end
