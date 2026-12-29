defmodule Agents.Ledger do
  @moduledoc """
  What the language model may cost in a day, and who may ask it now. For the time when there
  is no gateway: the file is the one the gateway keeps, in the same words, so that whoever
  takes over goes on with the same day and not with a second budget.

  Whoever asks takes a turn first and settles it afterwards. Turns on their way count as
  spent, so the ceiling holds with several at once, and who dies in the middle of one pays:
  the provider may charge for an answer that never arrived.
  """
  use GenServer
  require Logger
  alias Agents.Clock

  @at_once 3
  # What a turn may cost, and what is written down when nobody said what it did.
  @reserved 0.002
  @unknown 0.0005
  # The rest of the budget is kept for answering people.
  @own_share 0.8
  @failures 4
  @pause 60_000

  @doc """
  Options: `budget` in dollars for a day, `file` where it is kept or nil, and `key`, whether
  there is a key at all.
  """
  def start_link(options), do: GenServer.start_link(__MODULE__, options, name: __MODULE__)

  @doc "A turn to ask, or nil. For a person there is more left than for what the characters want for themselves."
  def turn(for_person? \\ true), do: GenServer.call(__MODULE__, {:turn, for_person?})

  @doc "The turn is over: `answered?`, and what it cost, or nil when nobody knows."
  def settle(turn, answered?, cost), do: GenServer.call(__MODULE__, {:settle, turn, answered?, cost})

  @doc "The day so far, as /api/players has it."
  def usage, do: GenServer.call(__MODULE__, :usage)

  @impl true
  def init(options) do
    # Turns that are cut off by the end of this process are written down, too.
    Process.flag(:trap_exit, true)
    today = options[:today] || (&Clock.today/0)
    budget = Keyword.fetch!(options, :budget)

    {:ok,
     %{
       budget: budget,
       file: options[:file],
       key: Keyword.fetch!(options, :key),
       today: today,
       ledger: read(options[:file], budget, today.()),
       turns: %{},
       failures: 0,
       paused_until: nil
     }}
  end

  @impl true
  def handle_call({:turn, for_person?}, {pid, _}, state) do
    state = roll(state)

    if affordable?(state, for_person?) do
      turn = Process.monitor(pid)
      {:reply, turn, put_in(state.turns[turn], pid)}
    else
      {:reply, nil, state}
    end
  end

  def handle_call({:settle, turn, answered?, cost}, _, state) when is_map_key(state.turns, turn) do
    Process.demonitor(turn, [:flush])
    state = %{state | turns: Map.delete(state.turns, turn)}
    {:reply, :ok, state |> charge(cost || @unknown) |> heed(answered?)}
  end

  def handle_call({:settle, _, _, _}, _, state), do: {:reply, :ok, state}

  def handle_call(:usage, _, state) do
    %{ledger: ledger} = state = roll(state)
    {:reply, Map.merge(ledger, %{budget: state.budget, thinking: state.key}), state}
  end

  @impl true
  def handle_info({:DOWN, turn, :process, _, _}, state) when is_map_key(state.turns, turn),
    do: {:noreply, charge(%{state | turns: Map.delete(state.turns, turn)}, @unknown)}

  def handle_info(_, state), do: {:noreply, state}

  @impl true
  def terminate(_, state), do: Enum.reduce(state.turns, state, fn _, state -> charge(state, @unknown) end)

  defp affordable?(state, for_person?) do
    turns = map_size(state.turns)

    state.key and (state.paused_until == nil or Clock.now() >= state.paused_until) and turns < @at_once and
      state.ledger.cost + (turns + 1) * @reserved < state.budget * if(for_person?, do: 1, else: @own_share)
  end

  defp heed(state, true), do: %{state | failures: 0}

  defp heed(%{failures: failures} = state, false) when failures + 1 >= @failures,
    do: %{state | failures: 0, paused_until: Clock.now() + @pause}

  defp heed(state, false), do: %{state | failures: state.failures + 1}

  defp charge(state, cost) do
    state = roll(state)
    ledger = %{state.ledger | cost: state.ledger.cost + cost, calls: state.ledger.calls + 1}
    write(state.file, ledger)
    %{state | ledger: ledger}
  end

  defp roll(%{ledger: %{day: day}} = state) do
    today = state.today.()
    if day == today, do: state, else: %{state | ledger: %{day: today, cost: 0, calls: 0}}
  end

  defp read(file, budget, today) do
    with true <- file != nil,
         {:ok, text} <- File.read(file),
         {:ok, %{"day" => day, "cost" => cost, "calls" => calls}} when is_number(cost) <- JSON.decode(text) do
      %{day: day, cost: cost, calls: calls}
    else
      reason when reason in [false, {:error, :enoent}] ->
        %{day: today, cost: 0, calls: 0}

      _ ->
        # It must not hand out a second budget for the same day.
        Logger.error("[model] #{file} is unreadable: nothing more is spent today")
        %{day: today, cost: budget, calls: 0}
    end
  end

  defp write(nil, _), do: :ok

  # Whole or not at all.
  defp write(file, ledger) do
    with {:error, reason} <- save(file, JSON.encode!(ledger)),
         do: Logger.error("[model] the day's costs could not be written down: #{reason}")
  end

  defp save(file, text), do: with(:ok <- File.write(file <> ".new", text), do: File.rename(file <> ".new", file))
end
