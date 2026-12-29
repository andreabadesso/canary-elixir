defmodule Agents.Mcp.Routines do
  @moduledoc """
  The routines of one character: programs that play it while its agent is not thinking.
  They run in the sandbox (`Agents.Mcp.Sandbox`); this process shows them the character,
  does what they ask for with the same tools an agent has, and keeps their logs. Those with
  autostart begin whenever the character comes into the world, and whenever the sandbox or
  this service was away; the others do not survive that.
  """
  use GenServer
  require Logger
  alias Agents.{Body, Guide, Spot}
  alias Agents.Mcp.{Refused, Sandbox, Schema, Signal, Soul, Text, Tools}

  @most_running 4
  # So many runs and so many lines of each are remembered.
  @kept 20
  @lines 300
  # The sandbox gives them half a second for their last words.
  @last_words 2_000
  # What only this service knows of a body.
  @ours ["carried", "worn", "quiver", "searched", "trade", "reflexes", "closed"]

  @doc "`accounts` knows the routines somebody saved, like `Agents.Mcp.Accounts`."
  def start_link({character, accounts}),
    do: GenServer.start_link(__MODULE__, {character, accounts}, name: via(character.name))

  @doc "Starts one: `{:ok, run}` or `{:error, reason}`."
  def start(name, routine, source, params) do
    case Sandbox.problem(source) do
      nil -> GenServer.call(via(name), {:start, routine, source, params})
      {:error, _} = error -> error
      problem -> {:error, "the routine does not compile: #{problem}"}
    end
  end

  @doc "Those that run or ran lately, the oldest first, as the tools tell them."
  def runs(name), do: for(run <- all(name), do: report(run))
  def running(name), do: for(%{status: "running"} = run <- all(name), do: run)

  @doc "One by its number or name, the latest, with the last lines of its log."
  def log(name, wanted, lines) do
    if run = name |> all() |> Enum.reverse() |> Enum.find(&means?(&1, wanted)) do
      lines = run.log |> Enum.take(lines) |> Enum.reverse()

      report(run) ++
        [
          log:
            for(
              {at, text} <- lines,
              do: "#{at |> DateTime.to_time() |> Time.to_iso8601() |> String.slice(0, 8)} #{text}"
            )
        ]
    end
  end

  @doc "Ends one, by its number or name, or all, and answers once they are over with what became of them."
  def stop(name, wanted \\ nil) do
    GenServer.call(via(name), {:stop, wanted}, :infinity)
  catch
    :exit, {:noproc, _} -> []
  end

  defp all(name) do
    GenServer.call(via(name), :all)
  catch
    :exit, {:noproc, _} -> []
  end

  defp via(name), do: {:via, Registry, {Agents.Names, {:routines, String.downcase(name)}}}

  def owner(run), do: "routine #{run.name}##{run.id}"

  @doc "A run as the tools tell it."
  def report(run) do
    [
      id: run.id,
      name: run.name,
      status: run.status,
      params: run.params,
      runningSeconds: round(((run.ended_at || now()) - run.started_at) / 1000),
      error: run.error,
      result: run.result && {:json, run.result},
      lastLog: run.log |> Enum.take(3) |> Enum.reverse() |> Enum.map(&elem(&1, 1))
    ]
  end

  # ---- the process

  @impl true
  def init({%{id: id, name: name}, accounts}) do
    {body, deaths} = Soul.follow(name)
    state = %{id: id, name: name, accounts: accounts, body: body, deaths: deaths}
    # Newest first. `up` is whether the sandbox is there, `began` whether the autostarts did since the body came.
    state = Map.merge(state, %{runs: [], calls: %{}, stopping: [], up: false, began: false})
    {:ok, join(state), {:continue, :begin}}
  end

  @impl true
  def handle_continue(:begin, state), do: {:noreply, begin(state)}

  @impl true
  def handle_call(:all, _, state), do: {:reply, Enum.reverse(state.runs), state}

  def handle_call({:start, name, source, params}, _, state) do
    case run(state, name, source, params) do
      {:ok, id, state} -> {:reply, {:ok, id}, state}
      {:error, _} = error -> {:reply, error, state}
    end
  end

  def handle_call({:stop, wanted}, from, state) do
    case for %{status: "running"} = run <- Enum.reverse(state.runs), wanted == nil or means?(run, wanted), do: run.id do
      [] ->
        {:reply, [], state}

      ids ->
        state = Enum.reduce(ids, state, &ask_to_stop(&2, &1, "stopped by the agent"))
        {:noreply, state |> Map.update!(:stopping, &[{from, ids} | &1]) |> answer_stopped()}
    end
  end

  @impl true
  def handle_info({:lived, events, body}, state) do
    was_here = state.body != nil
    died = for %{type: "died", at: at} <- events, do: at
    state = show(%{state | deaths: died ++ state.deaths}, body)

    for %{status: "running", id: id} <- state.runs, event <- events do
      Sandbox.tell("event", run: id, event: told(event))
    end

    cond do
      body == nil and was_here ->
        ids = for %{status: "running", id: id} <- state.runs, do: id
        {:noreply, Enum.reduce(ids, %{state | began: false}, &ask_to_stop(&2, &1, "the character left the world"))}

      body != nil and not was_here ->
        {:noreply, begin(state)}

      true ->
        {:noreply, state}
    end
  end

  def handle_info({:sandbox, :up}, state), do: {:noreply, begin(%{state | up: true})}

  def handle_info({:sandbox, :down}, state) do
    ids = for %{status: "running", id: id} <- state.runs, do: id
    state = Enum.reduce(ids, state, &finish(&2, &1, "failed", "the sandbox was restarted", nil))
    {:noreply, %{state | up: false, began: false}}
  end

  def handle_info({:sandbox, id, message}, state) do
    if Enum.any?(state.runs, &(&1.id == id and &1.status == "running")),
      do: {:noreply, hear(message, id, state)},
      else: {:noreply, state}
  end

  # What a routine asked for is done: it sees what came of it before it hears of it.
  def handle_info({ref, {answer, body}}, state) when is_map_key(state.calls, ref) do
    Process.demonitor(ref, [:flush])
    {{id, call}, calls} = Map.pop(state.calls, ref)
    state = refresh(%{state | calls: calls}, body)
    answer(id, call, answer)
    {:noreply, state}
  end

  def handle_info({:DOWN, ref, :process, _, _}, state) when is_map_key(state.calls, ref) do
    {{id, call}, calls} = Map.pop(state.calls, ref)
    answer(id, call, {:error, "something broke on the server side"})
    {:noreply, %{state | calls: calls}}
  end

  # The process that speaks with the sandbox.
  def handle_info({:DOWN, ref, :process, _, _}, %{sandbox: ref} = state) do
    {:noreply, state} = handle_info({:sandbox, :down}, state)
    {:noreply, state |> join() |> begin()}
  end

  def handle_info(:join, state), do: {:noreply, state |> join() |> begin()}

  def handle_info({:last_words, id}, state) do
    if Enum.any?(state.runs, &(&1.id == id and &1.status == "running")) do
      Sandbox.tell("gone", run: id)
      {:noreply, finish(state, id, "stopped", nil, nil)}
    else
      {:noreply, state}
    end
  end

  def handle_info(_, state), do: {:noreply, state}

  # ---- beginning

  defp join(state) do
    pid = Process.whereis(Sandbox) || exit(:noproc)
    state |> Map.put(:sandbox, Process.monitor(pid)) |> Map.put(:up, Sandbox.join())
  catch
    :exit, _ ->
      Process.send_after(self(), :join, 1_000)
      state |> Map.put(:sandbox, nil) |> Map.put(:up, false)
  end

  defp begin(%{up: true, began: false, body: body} = state) when body != nil do
    for(%{autostart: true} = routine <- state.accounts.routines(state.id), do: routine)
    |> Enum.reduce(%{state | began: true}, fn routine, state ->
      # What does not compile fails at once and says so.
      case run(state, routine.name, routine.source, %{}) do
        {:ok, _, state} -> state
        {:error, reason} -> refuse_to_begin(state, reason)
      end
    end)
  rescue
    error -> refuse_to_begin(%{state | began: true}, Exception.message(error))
  catch
    :exit, _ -> refuse_to_begin(%{state | began: true}, "the database did not answer")
  end

  defp begin(state), do: state

  defp refuse_to_begin(state, reason) do
    Soul.note(state.name, "routine_ended", "Autostart failed: #{reason}", notable: true)
    state
  end

  defp run(state, name, source, params) do
    # The soul hears of changes a moment later.
    state = refresh(state, Body.state(state.name))
    running = for %{status: "running"} = run <- state.runs, do: run

    cond do
      state.body == nil ->
        {:error, "#{state.name} is not in the world"}

      length(running) >= @most_running ->
        {:error, "at most #{@most_running} routines run at once: stop one first"}

      Enum.any?(running, &(&1.name == name)) ->
        {:error, ~s("#{name}" is already running: stop it first)}

      true ->
        with {:ok, id} <- Sandbox.start(name, source, params, Tools.act_names(), view(state)) do
          run = %{id: id, name: name, params: params, status: "running", signal: Signal.new(), log: []}
          run = Map.merge(run, %{started_at: now(), ended_at: nil, error: nil, result: nil})
          {:ok, id, %{state | runs: Enum.take([run | state.runs], @kept)}}
        end
    end
  end

  # ---- ending

  # Whatever it is doing ends with it, and it gets a moment for its last words.
  defp ask_to_stop(state, id, reason) do
    Sandbox.tell("stop", run: id, reason: reason)
    Signal.give(Enum.find(state.runs, &(&1.id == id)).signal, :gone)
    Process.send_after(self(), {:last_words, id}, @last_words)
    state
  end

  defp finish(state, id, status, error, result) do
    run = Enum.find(state.runs, &(&1.id == id))
    Signal.give(run.signal, :gone)

    outcome =
      case status do
        "failed" -> "failed: #{error}"
        "finished" -> "finished#{result && ": #{result}"}"
        "stopped" -> "stopped"
      end

    text = "Routine #{run.name} #{outcome}"
    Soul.note(state.name, "routine_ended", text, notable: status != "stopped", data: [routine: id])
    ended = %{status: status, error: if(status == "failed", do: error), result: result, ended_at: now()}
    state |> change(id, &Map.merge(&1, ended)) |> answer_stopped()
  end

  defp answer_stopped(state) do
    over? = fn id -> not Enum.any?(state.runs, &(&1.id == id and &1.status == "running")) end
    {done, stopping} = Enum.split_with(state.stopping, fn {_, ids} -> Enum.all?(ids, over?) end)

    for {from, ids} <- done,
        do: GenServer.reply(from, for(id <- ids, run = Enum.find(state.runs, &(&1.id == id)), do: report(run)))

    %{state | stopping: stopping}
  end

  # ---- what the sandbox says of a run

  defp hear(%{"do" => "log", "lines" => lines}, id, state) do
    at = DateTime.utc_now()
    fresh = lines |> Enum.reverse() |> Enum.map(&{at, &1})
    change(state, id, &%{&1 | log: Enum.take(fresh ++ &1.log, @lines)})
  end

  defp hear(%{"do" => "notify", "text" => text}, id, state) do
    %{name: name} = Enum.find(state.runs, &(&1.id == id))
    Soul.note(state.name, "routine_says", "#{name}: #{text}", from: name, notable: true, data: [routine: id])
    state
  end

  defp hear(%{"do" => "call", "call" => call, "name" => name, "args" => args}, id, state) do
    run = Enum.find(state.runs, &(&1.id == id))
    play = %{name: state.name, signal: run.signal, until: :infinity, owner: owner(run)}

    task =
      Task.Supervisor.async_nolink(Agents.Tasks, fn ->
        answer = act(name, JSON.decode!(args), play)
        body = Body.state(play.name)
        # What the soul heard until now is in the mailbox before this answer: nothing older comes after it.
        Soul.wanted?(play.name)
        {answer, body}
      end)

    put_in(state.calls[task.ref], {id, call})
  end

  defp hear(%{"do" => "ended", "status" => status} = message, id, state),
    do: finish(state, id, status, message["error"], message["result"])

  defp hear(_, _, state), do: state

  # ---- doing

  defp act(name, given, play) do
    tool = Tools.act(name)

    case Schema.check_strictly(tool.takes, given) do
      {:ok, arguments} -> {:ok, Text.encode(tool.act.(play, arguments))}
      {:error, issues} -> {:error, "#{name}: #{issues}"}
    end
  rescue
    refused in Refused -> {:error, refused.message}
    error -> broke(name, Exception.message(error))
  catch
    :exit, {:shutdown, :gone} -> {:error, "the character left the world"}
    :exit, _ -> broke(name, "exit")
  end

  defp broke(name, why) do
    Logger.error("[routines] #{name}: #{why}")
    {:error, "something broke on the server side"}
  end

  defp answer(id, call, {:ok, value}), do: Sandbox.tell("answer", run: id, call: call, value: value)
  defp answer(id, call, {:error, reason}), do: Sandbox.tell("answer", run: id, call: call, error: reason)

  # ---- showing

  # Whether it is in the world at all is for the soul to say.
  defp refresh(state, body), do: if(state.body && body, do: show(state, body), else: state)

  defp show(state, body) do
    changed? = body != nil and body != state.body
    state = %{state | body: body}
    ids = for %{status: "running", id: id} <- state.runs, do: id
    if changed? and ids != [], do: Sandbox.tell("view", runs: ids, view: view(state))
    state
  end

  # What `bot.state` shows.
  defp view(%{body: body} = state) do
    here = Spot.at(body["pos"])

    items =
      for %{name: name, count: count} <- body["carried"],
          reduce: %{},
          do: (all -> Map.update(all, name, count, &(&1 + count)))

    creatures =
      for one <- body["creatures"] do
        monster? = one["kind"] == "monster"
        facts = Atlas.Lore.monster(Atlas.shared().lore, one["name"])

        Map.merge(one, %{
          "distance" => Spot.distance(Spot.at(one), here),
          "exp" => facts[:exp],
          "hostile" => monster? and !one["master"] and Guide.hostile?(one["name"])
        })
      end

    more = %{
      "items" => items,
      "deaths" => Enum.reverse(state.deaths),
      "where" => Guide.describe(here),
      "creatures" => creatures
    }

    body |> Map.drop(@ours) |> Map.merge(more) |> Text.encode()
  end

  defp told(event) do
    event
    |> Map.take([:seq, :at, :type, :text, :from, :data, :notable])
    |> Map.put(:fromKind, event.from_kind)
    |> Map.to_list()
  end

  # ---- small things

  defp change(state, id, fun),
    do: %{state | runs: Enum.map(state.runs, &if(&1.id == id, do: fun.(&1), else: &1))}

  # A number may come as text.
  defp means?(run, wanted), do: run.name == wanted or to_string(run.id) == to_string(wanted)

  defp now, do: System.os_time(:millisecond)
end
