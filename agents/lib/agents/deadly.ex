defmodule Agents.Deadly do
  @moduledoc """
  Places that killed a character: it hunts elsewhere for some hours, or it would walk
  back to the same death all day. A list of `{place, until}`, oldest first, by the clock on
  the wall: it is kept with the memories of the player (`Agents.Memory`).
  """

  @avoided 6 * 3_600_000
  # Counted across floors: the monsters of a fort live on several.
  @same_place 60
  # After this many deaths the usual choice is too hard.
  @too_hard 2
  @fewest 4
  @most 12

  def add(places, at, now), do: places ++ [{at, now + @avoided}]
  def recent(places, now), do: Enum.filter(places, fn {_, until} -> until > now end)

  @doc "How many hunts to look for, so that enough are left."
  def wanted(places), do: min(@most, @fewest + length(places))

  @doc """
  The hunts away from these places, and the places that still count. With all of them
  deadly, the one that killed longest ago gets another chance.
  """
  def safe([], places), do: {[], places}
  def safe(hunts, []), do: {hunts, []}

  def safe(hunts, [_ | later] = places) do
    case Enum.reject(hunts, fn %{at: at} -> Enum.any?(places, &near?(&1, at)) end) do
      [] -> safe(hunts, later)
      left -> {left, places}
    end
  end

  defp near?({{x, y, _}, _}, {to_x, to_y, _}), do: max(abs(x - to_x), abs(y - to_y)) <= @same_place

  @doc """
  One hunt for each character, always the same for the same choices, so they do not pile
  up. Whoever keeps dying needs weaker monsters.
  """
  def choose([], _, _), do: nil
  def choose(hunts, places, _) when length(places) >= @too_hard, do: Enum.min_by(hunts, & &1.exp)
  def choose(hunts, _, place), do: Enum.at(hunts, rem(place, length(hunts)))
end
