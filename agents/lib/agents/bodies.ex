defmodule Agents.Bodies do
  @moduledoc "Bodies of characters that belong to people, for as long as somebody here plays them."
  use DynamicSupervisor
  alias Agents.Body

  def start_link(options), do: DynamicSupervisor.start_link(__MODULE__, options, name: __MODULE__)

  @impl true
  def init(_), do: DynamicSupervisor.init(strategy: :one_for_one, max_restarts: 30, max_seconds: 60)

  @doc "Makes sure that a character has a body here."
  def ensure(name) do
    if Registry.lookup(Agents.Names, name) == [],
      do: DynamicSupervisor.start_child(__MODULE__, {Body, name: name})

    :ok
  end

  @doc "Takes that body away again; the character itself stays where it is."
  def drop(name) do
    for {pid, _} <- Registry.lookup(Agents.Names, name), do: DynamicSupervisor.terminate_child(__MODULE__, pid)
    :ok
  end
end
