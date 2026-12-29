defmodule Agents.Secret do
  @moduledoc """
  Something that goes out where it is asked for and is never written down: a process that
  falls leaves all it knows in the log.
  """
  @derive {Inspect, only: []}
  @enforce_keys [:value]
  defstruct [:value]

  def new(value), do: %__MODULE__{value: value}

  @doc "Whether somebody else knows it."
  def known?(%__MODULE__{value: value}, words), do: Plug.Crypto.secure_compare(to_string(words), value)

  defimpl JSON.Encoder do
    def encode(%{value: value}, encoder), do: encoder.(value, encoder)
  end
end
