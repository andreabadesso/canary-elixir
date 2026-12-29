defmodule Agents.Mcp.Supervisor do
  @moduledoc """
  Everything behind /mcp. `accounts` knows what agents own, like `Agents.Mcp.Accounts`,
  `file` is where the characters that play are remembered, or nil, and `routines` the
  socket of the sandbox, without which there are no routines.
  """
  use Supervisor
  alias Agents.Mcp.{Sandbox, Sessions, Souls}

  def start_link(options), do: Supervisor.start_link(__MODULE__, options, name: __MODULE__)

  @impl true
  def init(options) do
    sandbox = if path = options[:routines], do: [{Sandbox, path}], else: []
    Supervisor.init([Sessions | sandbox] ++ [{Souls, options}], strategy: :one_for_one)
  end
end
