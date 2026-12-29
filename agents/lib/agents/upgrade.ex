defmodule Agents.Upgrade do
  @moduledoc """
  Loads a new build into the running service: parties, players and connections go on, and
  what they do next is done by the new code. When the new build cannot be had that way it
  says why, and nothing happens: then the service has to be restarted.

  Every module has room for two versions, the current and the old one. A process that is
  in the middle of something goes on with the old one until that is done. Whoever has long
  walks or hunts beside itself has a `renew/1`, which begins them again and gives back what
  the process keeps. What still runs code from before the last upgrade is never killed: the
  next one has to wait for it.

  What a process keeps was made by the old code. If the new `init/1` differs, the module
  needs a `migrate/1`, written along with it, which turns the one into the other. Nobody
  sees by itself when something further inside changes, such as what a tuple in a list
  means: then processes fall, the old code comes back, and those that fell begin anew. So
  a new build has to be tried on the one before it, with a party on its way.
  """
  use GenServer
  require Logger
  alias Agents.Upgrade.Package

  # How long to wait for processes to leave the code of the upgrade before the last.
  @leave 20_000
  # So long something that is in the way may take to end, and so often it is tried again.
  @patience 180_000
  @again 5_000
  @settle 3_000

  def start_link(options), do: GenServer.start_link(__MODULE__, options, name: __MODULE__)

  @doc """
  What would come of the build in that directory: `{:ok, how many modules}`, or
  `{:restart, reasons}`. `environment` is that of the service with the new build.
  """
  def check(root, environment), do: GenServer.call(__MODULE__, {:check, root, settings(environment)}, 120_000)

  @doc """
  Loads it: `{:ok, how many modules}`, `{:restart, reasons}`, `{:later, reasons}` when
  something was in the way that ends, but not for minutes, or `{:broken, reasons}` when the
  service needs a restart now.
  """
  def load(root, environment, patience \\ @patience), do: load_until(root, settings(environment), now() + patience)

  defp load_until(root, settings, until) do
    case GenServer.call(__MODULE__, {:load, root, settings}, 180_000) do
      {:later, reasons} ->
        if now() < until do
          Process.sleep(@again)
          load_until(root, settings, until)
        else
          {:later, reasons}
        end

      answer ->
        answer
    end
  end

  @impl true
  def init(options), do: {:ok, %{package: Package.read(to_string(options[:root]))}}

  @impl true
  def handle_call(request, _, state) do
    handle(request, state)
  catch
    kind, reason ->
      # Without what it was about: that may be anything a process knows.
      Logger.error("[upgrade] #{why(kind, reason)}\n" <> Exception.format_stacktrace(places(__STACKTRACE__)))
      # In the middle of an exchange nobody knows how far it came.
      what = if Process.put(:exchanging, false), do: :broken, else: :restart
      {:reply, {what, ["the upgrade failed: #{why(kind, reason)}"]}, state}
  end

  defp why(:error, reason), do: inspect(Exception.normalize(:error, reason).__struct__)
  defp why(kind, _), do: "#{kind}"

  defp places(stack), do: for({module, name, arity, at} <- stack, do: {module, name, arity(arity), at})
  defp arity(arguments) when is_list(arguments), do: length(arguments)
  defp arity(arity), do: arity

  defp handle({:check, root, settings}, state) do
    answer = with {:ok, new} <- compare(state.package, root, settings), do: count(state.package, new)
    {:reply, answer, state}
  end

  defp handle({:load, root, settings}, state) do
    with {:ok, new} <- compare(state.package, root, settings),
         :ok <- exchange(state.package, new) do
      count = count(state.package, new)
      Logger.info("[upgrade] #{elem(count, 1)} modules of #{root}")
      {:reply, count, %{state | package: new}}
    else
      {what, reasons} = answer ->
        Logger.warning("[upgrade] #{what}: #{Enum.join(reasons, "; ")}")
        {:reply, answer, state}
    end
  end

  defp count(old, new), do: {:ok, length(Package.changed(old, new))}

  defp compare(old, root, settings) do
    case Package.read(root) do
      nil ->
        {:restart, ["there is no build of this service in #{root}"]}

      new ->
        case other(settings) ++ Package.obstacles(old, new, supervisors()) do
          [] -> {:ok, new}
          reasons -> {:restart, reasons}
        end
    end
  end

  # What it is told at the start is not read again.
  defp other(theirs) do
    ours = settings(System.get_env())
    for name <- Enum.uniq(Map.keys(ours) ++ Map.keys(theirs)), ours[name] != theirs[name], do: "#{name} differs"
  end

  # What config/runtime.exs reads, and the machine. Sums only: this gets written down.
  defp settings(environment) do
    for {name, value} <- environment,
        name =~ ~r/^((AGENTS|PARTY|PLAYERS|OPENROUTER|GOD)_|ERL_FLAGS$|RELEASE_(MODE|DISTRIBUTION)$)/,
        into: %{},
        do: {name, :erlang.md5(value)}
  end

  defp supervisors do
    modules =
      for {_, {:supervisor, module, _}} <- processes(), do: module

    Enum.uniq([Agents.Application | modules])
  end

  # ---- the exchange

  defp exchange(old, new) do
    changed = Package.changed(old, new)
    servers = servers()

    with :ok <- forgotten(servers, changed),
         :ok <- leave(changed),
         {:ok, prepared} <- prepare(changed, new),
         {:ok, held} <- hold(above(servers)) do
      try do
        change(old, new, changed, prepared, servers)
      after
        for {pid, _} <- held, do: :sys.resume(pid)
      end
    end
  end

  # The supervisors are held meanwhile, for some seconds: nobody begins with new code that
  # has not proved itself, falls, and begins again until much more is gone than that one.
  defp change(old, new, changed, prepared, servers) do
    migrating = Package.migrating(old, new)

    with {:ok, held} <- hold(for {_, module} = server <- servers, module in migrating, do: server) do
      Process.put(:exchanging, true)
      watched = for {pid, module} <- servers, into: %{}, do: {Process.monitor(pid), module}
      :ok = :code.finish_loading(prepared)
      look_in(new, old)
      failed = for {pid, module} <- held, not migrated?(pid, module), do: "#{inspect(module)} could not migrate"
      # Those that could not are better begun anew than left with what they cannot read.
      for {pid, _} <- held, do: :sys.resume(pid)
      renew(servers)
      gone = fallen(watched, now() + @settle)
      answer = if failed ++ gone == [], do: :ok, else: back(old, new, changed, failed ++ gone)
      for {ref, _} <- watched, do: Process.demonitor(ref, [:flush])
      Process.put(:exchanging, false)
      answer
    end
  end

  # What nobody has used yet is loaded from the new place when somebody does.
  defp look_in(new, old) do
    :code.replace_path(:canary_agents, to_charlist(new.ebin))
    :code.add_patha(to_charlist(new.consolidated))
    :code.del_path(to_charlist(old.consolidated))
  end

  defp prepare(modules, package) do
    files =
      for module <- modules, {_, file} <- [package.modules[module]] do
        {module, to_charlist(file), File.read!(file)}
      end

    case :code.prepare_loading(files) do
      {:ok, prepared} -> {:ok, prepared}
      {:error, reasons} -> {:restart, for({module, why} <- reasons, do: "#{inspect(module)}: #{inspect(why)}")}
    end
  end

  # A function that somebody keeps ends with the code it is from, and that goes when the
  # next but one comes. `&Module.name/1` is none of them: it finds the newest.
  defp forgotten(servers, changed) do
    kept =
      for {pid, module} <- servers, why <- kept(pid, changed), do: "#{inspect(module)} #{why}"

    if kept == [], do: :ok, else: {:later, Enum.uniq(kept)}
  end

  defp kept(pid, changed) do
    case quietly(fn -> {:ok, :sys.get_state(pid, 1_000)} end) do
      {:ok, state} ->
        for kept <- functions(state),
            from = from(:erlang.fun_info(kept, :module), :erlang.fun_info(kept, :new_uniq)),
            from in changed,
            do: "keeps a function of the #{inspect(from)} before this one"

      nil ->
        if Process.alive?(pid), do: ["is busy"], else: []
    end
  end

  @doc "The functions somewhere in what a process keeps that end with the code they are from."
  def functions(kept) when is_function(kept),
    do: if(:erlang.fun_info(kept, :type) == {:type, :local}, do: [kept], else: [])

  def functions([one | more]), do: functions(one) ++ functions(more)
  def functions(kept) when is_tuple(kept), do: kept |> Tuple.to_list() |> functions()
  def functions(kept) when is_map(kept), do: kept |> :maps.to_list() |> functions()
  def functions(_), do: []

  defp from({:module, module}, {:new_uniq, version}), do: if(version != module.module_info(:md5), do: module)

  # Nobody may run the code from before the last upgrade when the next is loaded.
  defp leave(modules) do
    if purged(modules) == [] do
      :ok
    else
      renew(servers())
      leave(modules, now() + @leave)
    end
  end

  defp leave(modules, until) do
    stuck = purged(modules)

    cond do
      stuck == [] ->
        :ok

      now() > until ->
        {:later, for(module <- stuck, do: "#{inspect(module)} from before the last upgrade is still at work")}

      true ->
        Process.sleep(250)
        leave(modules, until)
    end
  end

  # Those that are not, because somebody is still in them.
  defp purged(modules), do: Enum.reject(modules, &:code.soft_purge/1)

  defp hold(servers) do
    Enum.reduce_while(servers, {:ok, []}, fn {pid, module} = server, {:ok, held} ->
      case quietly(fn -> :sys.suspend(pid, 1_000) end) do
        :ok ->
          {:cont, {:ok, [server | held]}}

        _ ->
          # It may hear of it after all.
          for {pid, _} <- [server | held], do: quietly(fn -> :sys.resume(pid, 1_000) end)
          {:halt, {:later, ["#{inspect(module)} is busy"]}}
      end
    end)
  end

  defp migrated?(pid, module) do
    quietly(fn ->
      :sys.replace_state(pid, &module.migrate/1)
      true
    end) == true
  end

  # The old code again, except for what this process is in the middle of.
  defp back(old, new, changed, reasons) do
    changed = Enum.filter(changed, &old.modules[&1]) -- [__MODULE__, Agents.Upgrade.Door]

    with :ok <- leave(changed), {:ok, prepared} <- prepare(changed, old) do
      :ok = :code.finish_loading(prepared)
      look_in(old, new)
      renew(servers())
      {:restart, reasons ++ ["the old code is back"]}
    else
      {_, more} -> {:broken, reasons ++ more}
    end
  end

  # Whoever is busy does it a little later.
  defp renew(servers) do
    for {pid, module} <- servers, function_exported?(module, :renew, 1) do
      quietly(fn -> :sys.replace_state(pid, &module.renew/1, 1_000) end)
    end
  end

  # ---- who runs here

  defp servers do
    for {pid, {module, :init, 1}} <- processes(), pid != self(), ours?(module), do: {pid, module}
  end

  defp above(servers) do
    above =
      for {pid, _} <- servers,
          {:dictionary, known} <- [Process.info(pid, :dictionary)],
          one <- known[:"$ancestors"] || [],
          into: MapSet.new(),
          do: if(is_atom(one), do: Process.whereis(one), else: one)

    for {pid, {:supervisor, module, _}} <- processes(), pid in above, do: {pid, module}
  end

  # They may end at any moment, as a party does when its leader leaves, but not by a mistake.
  # The first one is enough.
  defp fallen(watched, until) do
    receive do
      {:DOWN, ref, _, _, reason} when is_map_key(watched, ref) ->
        if in_order?(reason), do: fallen(watched, until), else: ["#{inspect(watched[ref])} fell: #{fault(reason)}"]
    after
      max(0, until - now()) -> []
    end
  end

  defp in_order?(reason), do: reason in [:normal, :shutdown, :noproc] or match?({:shutdown, _}, reason)

  # The rest of it is in the log.
  defp fault({%{__exception__: true, __struct__: kind}, _}), do: inspect(kind)
  defp fault({reason, _}) when is_atom(reason), do: "#{reason}"
  defp fault(reason) when is_atom(reason), do: "#{reason}"
  defp fault(_), do: "see the log"

  defp ours?(module), do: String.starts_with?(Atom.to_string(module), "Elixir.Agents.")

  defp processes do
    for pid <- Process.list(),
        {:dictionary, known} <- [Process.info(pid, :dictionary)],
        call when call != nil <- [known[:"$initial_call"]],
        do: {pid, call}
  end

  defp quietly(ask) do
    ask.()
  catch
    _, _ -> nil
  end

  defp now, do: System.monotonic_time(:millisecond)
end
