defmodule Edge.Attempts do
  @moduledoc """
  Wrong passwords in the last minutes, by address and by account. The limit of an
  account does not hold for an address that has entered it before: a stranger
  who guesses must not lock the owner out.

  The website counts otherwise, see `turn?/2`: every attempt with a name, right or wrong.
  """
  use GenServer

  @window :timer.minutes(5)
  @remember :timer.hours(24 * 30)
  @by_address 15
  @by_account 30
  @turns 12
  @turns_last :timer.minutes(10)

  def start_link(options), do: GenServer.start_link(__MODULE__, options, name: __MODULE__)

  def allowed?(address, account, now \\ now()) do
    count({:address, address}, now) < @by_address and
      (known?(address, account, now) or count({:account, account}, now) < @by_account)
  end

  def wrong(address, account, now \\ now()) do
    for who <- [{:address, address}, {:account, account}] do
      slot = {who, div(now, @window)}
      :ets.update_counter(__MODULE__, slot, 1, {slot, 0, now + 2 * @window})
    end

    :ok
  end

  def right(address, account, now \\ now()) do
    :ets.insert(__MODULE__, {{:known, address, account}, 1, now + @remember})
    :ok
  end

  @doc "Counts one more of those who come with this and says whether it may go on: twelve in ten minutes."
  def turn?(who, now \\ now()) do
    slot = {:turn, who}
    if :ets.lookup_element(__MODULE__, slot, 3, 0) < now, do: :ets.delete(__MODULE__, slot)
    :ets.update_counter(__MODULE__, slot, 1, {slot, 0, now + @turns_last}) <= @turns
  end

  # This window, and the part of the one before that is still less than a window ago.
  defp count(who, now) do
    window = div(now, @window)
    left = 1 - rem(now, @window) / @window
    in_window(who, window) + in_window(who, window - 1) * left
  end

  defp in_window(who, window), do: :ets.lookup_element(__MODULE__, {who, window}, 2, 0)

  defp known?(address, account, now) do
    :ets.lookup_element(__MODULE__, {:known, address, account}, 3, 0) > now
  end

  defp now, do: System.system_time(:millisecond)

  @impl true
  def init(_) do
    :ets.new(__MODULE__, [:named_table, :public, write_concurrency: true])
    :timer.send_interval(@window, :sweep)
    {:ok, nil}
  end

  @impl true
  def handle_info(:sweep, state) do
    :ets.select_delete(__MODULE__, [{{:_, :_, :"$1"}, [{:<, :"$1", now()}], [true]}])
    {:noreply, state}
  end
end
