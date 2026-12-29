defmodule Edge.GameSocket do
  @moduledoc """
  One browser in the game: a process of its own between its WebSocket and the world.
  It reads only the first packet, to put a ticket in the place of the session; the
  rest is between the two of them. Neither side is read faster than the other takes.
  Closes with 1000 when the world ended the visit and 1012 when the world went away.
  """
  @behaviour WebSock
  require Logger
  alias Edge.{Accounts, Sessions, Wire, World}

  @first_words 15_000
  # The client dies when a socket closes in the instant it opens.
  @courtesy 500

  @impl true
  def init(address) do
    case World.connect(Application.fetch_env!(:canary_edge, :game_port)) do
      {:ok, world} ->
        :ok = :inet.setopts(world, active: :once)
        Process.send_after(self(), :too_late, @first_words)
        {:ok, %{address: address, world: world, heard: "", ticket: nil}}

      {:error, _} ->
        World.look()
        Process.send_after(self(), :nobody_there, @courtesy)
        {:ok, %{address: address, world: nil, heard: "", ticket: nil}}
    end
  end

  @impl true
  def handle_in(_, %{world: nil} = state), do: {:ok, state}
  def handle_in({data, opcode: :binary}, %{heard: nil} = state), do: send_to_world(data, state)

  def handle_in({data, opcode: :binary}, state) do
    heard = state.heard <> data

    case Wire.read_entrance(heard) do
      {:ok, entrance} -> enter(entrance, state)
      {:outdated, key} -> dismiss(key, state)
      :more -> {:ok, %{state | heard: heard}}
      :error -> {:stop, :normal, 1002, state}
    end
  end

  def handle_in(_, state), do: {:stop, :normal, 1003, state}

  @impl true
  def handle_info({:tcp, world, data}, %{world: world} = state) do
    :ok = :inet.setopts(world, active: :once)
    # The challenge comes before the entrance; whatever comes after it answers the ticket.
    {:push, {:binary, data}, if(state.heard == nil, do: forget_ticket(state), else: state)}
  end

  def handle_info({:tcp_closed, world}, %{world: world} = state), do: {:stop, :normal, farewell(), state}
  def handle_info({:tcp_error, world, _}, %{world: world} = state), do: {:stop, :normal, farewell(), state}
  def handle_info(:nobody_there, state), do: {:stop, :normal, 1012, state}
  def handle_info(:dismissed, state), do: {:stop, :normal, 1000, state}
  def handle_info(:too_late, %{heard: heard} = state) when heard != nil, do: {:stop, :normal, 1002, state}
  def handle_info(_, state), do: {:ok, state}

  @impl true
  def terminate(_, state) do
    if state[:world], do: :gen_tcp.close(state.world)
    if state[:ticket], do: forget_ticket(state)
    :ok
  end

  defp enter(%{session: session, swap: swap, rest: rest}, state) do
    # A session nobody knows goes on as it is: the world refuses it in its own words.
    ticket =
      case Sessions.ticket(session) do
        {:ok, ticket} -> ticket
        :unknown -> nil
      end

    unknown = String.duplicate("-", byte_size(session))
    send_to_world(swap.(ticket || unknown) <> rest, %{state | heard: nil, ticket: ticket})
  rescue
    error in [DBConnection.ConnectionError, MyXQL.Error] ->
      Logger.error("entrance without the database: #{error |> Exception.message() |> String.split("\n") |> hd()}")
      {:stop, :normal, 1013, state}
  end

  # A page from before an update. At these words of the world it logs in again by itself,
  # and is told there to be loaded again. It reads nothing more once the socket is closed.
  defp dismiss(key, state) do
    :gen_tcp.close(state.world)
    Process.send_after(self(), :dismissed, @courtesy)
    {:push, {:binary, Wire.dismissal(key, "Your session has expired. Please log in again.")}, %{state | world: nil}}
  end

  defp send_to_world(data, state) do
    case :gen_tcp.send(state.world, data) do
      :ok -> {:ok, state}
      {:error, _} -> {:stop, :normal, farewell(), state}
    end
  end

  defp forget_ticket(%{ticket: nil} = state), do: state

  defp forget_ticket(%{ticket: ticket} = state) do
    Task.Supervisor.start_child(Edge.Tasks, fn -> Accounts.forget(ticket) end)
    %{state | ticket: nil}
  end

  defp farewell, do: if(World.look() == :away, do: 1012, else: 1000)
end
