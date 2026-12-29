defmodule Agents.Spot do
  @moduledoc "Positions: `{x, y, z}` here and in the atlas, `%{\"x\" => ...}` on the way to and from the world."

  # Another floor: further than anything on this one.
  @far 1_000_000

  def at(%{"x" => x, "y" => y, "z" => z}), do: {x, y, z}
  def json({x, y, z}), do: %{x: x, y: y, z: z}
  def distance({ax, ay, z}, {bx, by, z}), do: max(abs(ax - bx), abs(ay - by))
  def distance(_, _), do: @far
end
