defmodule Agents.Mcp.Signal do
  @moduledoc """
  A flag that tells somebody at work to come to an end: `:urgent`, something happened that
  the agent has to know now, or `:gone`, nobody waits for the result. Anybody may give it,
  and looking at it costs nothing.
  """
  @meanings %{urgent: 1, gone: 2}

  def new, do: :atomics.new(1, [])
  def give(signal, what), do: :atomics.put(signal, 1, @meanings[what])
  def given?(signal), do: :atomics.get(signal, 1) != 0
end
