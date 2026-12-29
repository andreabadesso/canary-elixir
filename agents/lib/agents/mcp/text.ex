defmodule Agents.Mcp.Text do
  @moduledoc """
  JSON the way the gateway writes it, because a model reads it: a list of pairs is an
  object whose names keep their order, what is nil is left out, and whole numbers have no
  dot. What stands behind `:json` is taken as it is. Of two pairs with one name the later value counts, in the earlier place.
  """

  def encode(value), do: value |> write() |> IO.iodata_to_binary()

  defp write([{name, _} | _] = pairs) when is_atom(name) or is_binary(name), do: object(pairs)
  defp write(list) when is_list(list), do: [?[, Enum.map_intersperse(list, ?,, &write/1), ?]]
  defp write(map) when is_map(map), do: map |> Map.to_list() |> object()
  defp write(number) when is_float(number) and trunc(number) == number, do: Integer.to_string(trunc(number))
  # What is JSON already.
  defp write({:json, text}), do: text
  # For what has to be said to be nothing.
  defp write(:null), do: "null"
  defp write(value), do: JSON.encode_to_iodata!(value)

  defp object(pairs) do
    pairs = for {name, value} <- pairs, do: {to_string(name), value}
    latest = Map.new(pairs)

    fields =
      for {name, _} <- Enum.uniq_by(pairs, &elem(&1, 0)), (value = latest[name]) != nil do
        [JSON.encode_to_iodata!(name), ?:, write(value)]
      end

    [?{, Enum.intersperse(fields, ?,), ?}]
  end
end
