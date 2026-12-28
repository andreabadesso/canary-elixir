defmodule Edge.Passwords do
  @moduledoc """
  Checks passwords, a few at a time: each check takes 64 MB and a processor, and the
  game runs on the same machine. The others wait in line, and a long line is refused.
  """
  use GenServer

  # The world stores "$salt$hash" and keeps the parameters in its config.lua:
  # memoryConst, temporaryConst and parallelism. These are the stock ones.
  @stock "m=65536,t=2,p=2"
  @line 20
  @patience 15_000

  def start_link(options) do
    {name, options} = Keyword.pop(options, :name, __MODULE__)
    GenServer.start_link(__MODULE__, options, name: name)
  end

  @doc "`{:ok, right?}`, or `:busy` when too many people are in line."
  def check(password, stored, server \\ __MODULE__) do
    # A function keeps the password out of whatever a crash writes down.
    GenServer.call(server, {:check, fn -> right?(password, stored) end}, @patience)
  catch
    :exit, _ -> :busy
  end

  @doc "Spends the time of a check, so that an unknown account answers no faster."
  def pretend(password, server \\ __MODULE__) do
    check(password, "$AAAAAAAAAAAAAAAAAAAAAA$AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA", server)
  end

  def right?(password, <<"$", _::binary>> = stored) do
    parameters = Application.get_env(:canary_edge, :argon2, @stock)
    Argon2.verify_pass(password, "$argon2id$v=19$" <> parameters <> stored)
  end

  # Accounts from before: SHA-1 in hexadecimal.
  def right?(password, stored) when byte_size(stored) == 40 do
    :crypto.hash_equals(Base.encode16(:crypto.hash(:sha, password), case: :lower), String.downcase(stored))
  end

  def right?(_, _), do: false

  @impl true
  def init(options) do
    {:ok, %{free: Keyword.get(options, :at_once, 1), line: :queue.new(), running: %{}}}
  end

  @impl true
  def handle_call({:check, work}, from, state) do
    if :queue.len(state.line) >= @line do
      {:reply, :busy, state}
    else
      {:noreply, next(%{state | line: :queue.in({from, work, deadline()}, state.line)})}
    end
  end

  @impl true
  def handle_info({ref, right?}, state) when is_map_key(state.running, ref) do
    Process.demonitor(ref, [:flush])
    {:noreply, finish(state, ref, {:ok, right?})}
  end

  def handle_info({:DOWN, ref, :process, _, _}, state) when is_map_key(state.running, ref) do
    {:noreply, finish(state, ref, :busy)}
  end

  def handle_info(_, state), do: {:noreply, state}

  defp finish(state, ref, answer) do
    {from, running} = Map.pop!(state.running, ref)
    GenServer.reply(from, answer)
    next(%{state | running: running, free: state.free + 1})
  end

  defp next(%{free: 0} = state), do: state

  defp next(state) do
    case :queue.out(state.line) do
      {:empty, _} ->
        state

      {{:value, {from, work, deadline}}, line} ->
        # Whoever asked has given up: nobody waits for this answer.
        if deadline < System.monotonic_time(:millisecond) do
          next(%{state | line: line})
        else
          %{ref: ref} = Task.Supervisor.async_nolink(Edge.Tasks, work)
          next(%{state | line: line, free: state.free - 1, running: Map.put(state.running, ref, from)})
        end
    end
  end

  defp deadline, do: System.monotonic_time(:millisecond) + @patience
end
