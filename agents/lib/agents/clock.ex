defmodule Agents.Clock do
  @moduledoc "The time: a clock that only goes forward for waits, and the one on the wall where the players live."

  # São Paulo has had no summer time since 2019.
  @offset -3 * 3600

  @doc "Milliseconds, only good for comparing: they may well be negative."
  def now, do: System.monotonic_time(:millisecond)

  @doc "Milliseconds since 1970, for times that somebody has to know after a restart."
  def wall, do: System.os_time(:millisecond)

  def hour, do: local().hour

  def today, do: local() |> NaiveDateTime.to_date() |> Date.to_iso8601()

  def local, do: DateTime.utc_now() |> DateTime.add(@offset) |> DateTime.to_naive()
end
