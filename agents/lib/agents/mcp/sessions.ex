defmodule Agents.Mcp.Sessions do
  @moduledoc "Which character each token entered the world with last. The keys are hashes of the tokens."
  use GenServer

  def start_link(_), do: GenServer.start_link(__MODULE__, nil, name: __MODULE__)

  def last(token) do
    case :ets.lookup(__MODULE__, token) do
      [{_, name}] -> name
      [] -> nil
    end
  end

  def plays(token, name), do: :ets.insert(__MODULE__, {token, name})

  @impl true
  def init(_), do: {:ok, :ets.new(__MODULE__, [:named_table, :public, read_concurrency: true])}
end
