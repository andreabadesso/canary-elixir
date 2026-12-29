defmodule Agents.Mcp.Souls do
  @moduledoc """
  The characters agents play here. With a file to remember them in, those that stay in the
  world while this service restarts are played on by it, and the gateway never takes them
  for its own.
  """
  use GenServer
  require Logger
  alias Agents.{Bodies, Link}
  alias Agents.Mcp.{Routines, Soul}

  def start_link(options), do: GenServer.start_link(__MODULE__, options, name: __MODULE__)

  @doc "Sees to it that this character, `%{id: _, name: _, account: _}`, has a body and a soul."
  def awake(character), do: GenServer.call(__MODULE__, {:awake, character})

  @impl true
  def init(options) do
    {:ok, souls} = DynamicSupervisor.start_link(strategy: :one_for_one, max_restarts: 30, max_seconds: 60)
    state = %{file: options[:file], accounts: options[:accounts], souls: souls, names: %{}}
    {:ok, Enum.reduce(remembered(state.file), state, &elem(embody(&1, &2), 1))}
  end

  @impl true
  def handle_call({:awake, character}, _, state) do
    if Soul.find(character.name) do
      {:reply, :ok, state}
    else
      {answer, state} = embody(character, state)
      remember(state)
      {:reply, answer, state}
    end
  end

  @impl true
  def handle_info({:DOWN, ref, :process, _, _}, state) do
    {character, names} = Map.pop(state.names, ref)

    if character do
      Bodies.drop(character.name)
      Link.release(character.name)
    end

    state = %{state | names: names}
    remember(state)
    {:noreply, state}
  end

  # Each under a supervisor of its own, which lasts until the soul has nothing left to do.
  # The routines hear everything from the soul, so they begin again with it.
  defp embody(character, state) do
    options = [strategy: :rest_for_one, auto_shutdown: :any_significant, max_restarts: 30, max_seconds: 60]

    child = %{
      id: character.name,
      type: :supervisor,
      restart: :transient,
      start: {Supervisor, :start_link, [[{Soul, character}, {Routines, {character, state.accounts}}], options]}
    }

    case DynamicSupervisor.start_child(state.souls, child) do
      {:ok, pid} -> {:ok, put_in(state.names[Process.monitor(pid)], character)}
      {:error, why} -> {{:error, inspect(why)}, state}
    end
  end

  # ---- the file: a line for each

  defp remembered(nil), do: []

  defp remembered(file) do
    with {:ok, text} <- File.read(file), {:ok, list} <- JSON.decode(text) do
      for %{"id" => id, "name" => name, "account" => account} <- list, do: %{id: id, name: name, account: account}
    else
      _ -> []
    end
  end

  defp remember(%{file: nil}), do: :ok

  # In one move, so that a crash leaves the old one or the new one.
  defp remember(%{file: file, names: names}) do
    with :ok <- File.write(file <> ".new", JSON.encode!(Map.values(names))), :ok <- File.rename(file <> ".new", file) do
      :ok
    else
      {:error, why} -> Logger.warning("[mcp] cannot remember who plays: #{why}")
    end
  end
end
