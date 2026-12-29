defmodule Agents.Mcp.Sandbox do
  @moduledoc """
  The way to the service that runs the routines, JavaScript that agents wrote: a process of
  its own behind a unix socket (gateway/src/runner.ts tells the messages). It knows nothing
  of the game; what a routine sees and does goes through `Agents.Mcp.Routines`.

  Whoever has routines calls `join/0`, and hears from then on:

    * `{:sandbox, :up}` and `{:sandbox, :down}`; with that all its routines are over
    * `{:sandbox, run, message}`, what the service says of one it started
  """
  use GenServer
  require Logger
  alias Agents.Mcp.Text

  @again 1_000
  @patience 10_000
  # Nothing it has to say is longer.
  @longest 4 * 1024 * 1024
  @away "routines are not available at the moment"

  def start_link(path), do: GenServer.start_link(__MODULE__, path, name: __MODULE__)

  @doc "Whether the service is there now."
  def join, do: GenServer.call(__MODULE__, :join)

  @doc "The routines that ship with the world, each `%{name: _, description: _, source: _}`."
  def templates, do: ask(:templates, [])

  @doc "What is wrong with a source before it runs, or nil."
  def problem(source), do: ask({:check, source}, {:error, @away})

  @doc "Starts one for the calling process, which joined: `{:ok, run}`."
  def start(name, source, params, actions, view),
    do: ask({:start, name, source, params, actions, view}, {:error, @away})

  @doc "Says something to the service: `kind` and the rest as in runner.ts."
  def tell(kind, more), do: GenServer.cast(__MODULE__, {:tell, [{:do, kind} | more]})

  defp ask(what, otherwise) do
    GenServer.call(__MODULE__, what, @patience)
  catch
    :exit, _ -> otherwise
  end

  # ---- the process

  @impl true
  def init(path) do
    send(self(), :connect)
    # The socket is `{:up, socket}` once the service said hello.
    {:ok, %{path: path, socket: nil, templates: [], next: 1, runs: %{}, owners: %{}, checks: %{}}}
  end

  @impl true
  def handle_call(:join, {pid, _}, state) do
    state = if is_map_key(state.owners, pid), do: state, else: put_in(state.owners[pid], Process.monitor(pid))
    {:reply, up?(state), state}
  end

  def handle_call(:templates, _, state), do: {:reply, state.templates, state}

  def handle_call({:check, source}, from, %{socket: {:up, _}} = state) do
    {ref, state} = number(state)
    say(state, do: "check", ref: ref, source: source)
    {:noreply, put_in(state.checks[ref], from)}
  end

  def handle_call({:start, name, source, params, actions, view}, {pid, _}, %{socket: {:up, _}} = state) do
    {run, state} = number(state)
    # As they were given, with what is nothing in them.
    params = {:json, JSON.encode_to_iodata!(params)}
    say(state, do: "start", run: run, name: name, source: source, params: params, actions: actions, view: view)
    {:reply, {:ok, run}, put_in(state.runs[run], pid)}
  end

  def handle_call(_, _, state), do: {:reply, {:error, @away}, state}

  @impl true
  def handle_cast({:tell, message}, state) do
    if up?(state), do: say(state, message)
    {:noreply, state}
  end

  @impl true
  def handle_info(:connect, state) do
    options = [:binary, packet: 4, packet_size: @longest, active: :once, send_timeout: 5_000, send_timeout_close: true]

    case :gen_tcp.connect({:local, state.path}, 0, options, 1_000) do
      {:ok, socket} ->
        {:noreply, %{state | socket: socket}}

      {:error, _} ->
        Process.send_after(self(), :connect, @again)
        {:noreply, state}
    end
  end

  def handle_info({:tcp, socket, data}, state) do
    state = data |> JSON.decode!() |> hear(state, socket)
    :inet.setopts(socket, active: :once)
    {:noreply, state}
  end

  def handle_info({:tcp_error, _, why}, state), do: {:noreply, lost(state, inspect(why))}
  def handle_info({:tcp_closed, _}, %{socket: nil} = state), do: {:noreply, state}
  def handle_info({:tcp_closed, _}, state), do: {:noreply, lost(state, "closed")}

  def handle_info({:DOWN, _, :process, pid, _}, state) do
    {gone, runs} = Map.split_with(state.runs, fn {_, owner} -> owner == pid end)
    if up?(state), do: for({run, _} <- gone, do: say(state, do: "gone", run: run))
    {:noreply, %{state | runs: runs, owners: Map.delete(state.owners, pid)}}
  end

  def handle_info(_, state), do: {:noreply, state}

  # ---- what it says

  defp hear(%{"do" => "hello", "templates" => templates}, state, socket) do
    Logger.info("[routines] the sandbox is here")
    for {owner, _} <- state.owners, do: send(owner, {:sandbox, :up})

    templates =
      for %{"name" => name, "description" => description, "source" => source} <- templates,
          do: %{name: name, description: description, source: source}

    %{state | socket: {:up, socket}, templates: templates}
  end

  defp hear(%{"do" => "checked", "ref" => ref} = message, state, _) do
    {from, checks} = Map.pop(state.checks, ref)
    if from, do: GenServer.reply(from, message["error"])
    %{state | checks: checks}
  end

  defp hear(%{"run" => run} = message, state, _) do
    if owner = state.runs[run], do: send(owner, {:sandbox, run, message})
    if message["do"] == "ended", do: %{state | runs: Map.delete(state.runs, run)}, else: state
  end

  defp lost(state, why) do
    if up?(state) do
      Logger.warning("[routines] the sandbox is gone: #{why}")
      for {owner, _} <- state.owners, do: send(owner, {:sandbox, :down})
      for {_, from} <- state.checks, do: GenServer.reply(from, {:error, @away})
    end

    Process.send_after(self(), :connect, @again)
    %{state | socket: nil, runs: %{}, checks: %{}}
  end

  # ---- small things

  defp up?(state), do: match?({:up, _}, state.socket)
  defp number(state), do: {state.next, %{state | next: state.next + 1}}

  # When it cannot be said the socket closes, and that is heard.
  defp say(%{socket: {:up, socket}}, message), do: :gen_tcp.send(socket, Text.encode(message))
end
