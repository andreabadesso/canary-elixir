defmodule Atlas.Queue do
  @moduledoc """
  What a search looks at next: the cheapest first, and among equals whoever came first,
  which finds slightly better ways than the latest first. Costs are multiples of five,
  so there are few different ones at a time, and each has a line of its own.
  """
  @step 5

  def new, do: {%{}, 0, 0}

  def push({lines, lowest, size}, cost, id) do
    lines =
      case lines do
        %{^cost => {front, back}} -> %{lines | cost => {front, [id | back]}}
        _ -> Map.put(lines, cost, {[id], []})
      end

    {lines, if(size == 0 or cost < lowest, do: cost, else: lowest), size + 1}
  end

  def pop({_, _, 0}), do: :empty

  # A front is never empty.
  def pop({lines, lowest, size}) do
    case lines do
      %{^lowest => {[id], []}} -> {id, {Map.delete(lines, lowest), lowest + @step, size - 1}}
      %{^lowest => {[id], back}} -> {id, {%{lines | lowest => {Enum.reverse(back), []}}, lowest, size - 1}}
      %{^lowest => {[id | front], back}} -> {id, {%{lines | lowest => {front, back}}, lowest, size - 1}}
      _ -> pop({lines, lowest + @step, size})
    end
  end
end
