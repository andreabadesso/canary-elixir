defmodule Agents.Hunting.Parties do
  @moduledoc """
  Whoever asks for a party gets one: decides who is missing, which band serves whom, and
  keeps on disk what a later life of the service needs to take the parties up again, with
  what each leader arranged. The parties themselves are `Agents.Hunting.Party`.
  """
  use GenServer
  require Logger
  alias Agents.{Bodies, Body, Clock, Link, Spot}
  alias Agents.Hunting.{Params, Party, Roster, Talks}

  @size 4
  # Vocations that make a full party, in the order they are missed.
  @wanted [:knight, :druid, :paladin, :mage]
  @watch 5_000
  # Everybody has a while to log in again.
  @comes_back 300_000
  @radius 20
  @names for band <- Roster.bands(), one <- band, into: MapSet.new(), do: String.downcase(one.name)

  @doc """
  Options: `key`, `gateway` and `accounts`, as for `Agents.Players`; `file`, where the
  parties are kept; `diary`, which gets a line for each that ended; `tactics`, the trained habits.
  """
  def start_link(options), do: GenServer.start_link(__MODULE__, Map.new(options), name: __MODULE__)

  @doc "The names of all companions for hire."
  def names, do: for(band <- Roster.bands(), one <- band, do: one.name)
  def companion?(name), do: String.downcase(name) in @names

  @doc "Fills the vocations missing next to a leader, and calls back who strayed: `{:ok, names}` of who came, or `{:error, text}`."
  def complete(leader, at, others) do
    key = String.downcase(leader.name)

    case GenServer.call(__MODULE__, {:begin, key}) do
      :ok ->
        try do
          fill(key, leader, at, others)
        after
          GenServer.cast(__MODULE__, {:end, key})
        end

      busy ->
        busy
    end
  end

  @doc "The process of the party of a leader, or nil."
  def party(leader), do: GenServer.call(__MODULE__, {:party, String.downcase(leader)})

  @doc "The hunt on autopilot, for somebody whose party is complete: `{:ok, %{monster => dens}}` or `{:error, reason}`."
  def drive(name, at, until_level, radius \\ @radius) do
    with pid when pid != nil <- party(name),
         :ok <- Bodies.ensure(name),
         :ok <- Body.enter(name),
         do: Party.drive(pid, at || Spot.at(Body.see(name)["pos"]), radius, until_level),
         else: (
           nil -> {:error, :no_party}
           error -> error
         )
  end

  def hand_over(name), do: with(pid when pid != nil <- party(name), do: Party.hand_over(pid)) || false
  def dismiss(name), do: with(pid when pid != nil <- party(name), do: Party.dismiss(pid) == :ok) || false

  @doc "All parties, for spectators."
  def report do
    for {_, pid} <- GenServer.call(__MODULE__, :all), report = quietly(fn -> Party.report(pid) end), do: report
  end

  # A party may end while it is asked.
  defp quietly(ask) do
    ask.()
  catch
    :exit, _ -> nil
  end

  # ---- in the process that asks

  defp fill(key, leader, at, others) do
    pid = party(key)
    {filled, outgrown} = (pid && quietly(fn -> Party.staff(pid, leader.level) end)) || {[], false}
    # They come back at the leader's new level.
    if outgrown, do: Party.dismiss(pid)
    {pid, filled} = if outgrown or pid == nil, do: {nil, []}, else: {pid, filled}

    # Companions dismissed a moment ago are still in the group: they fill no place.
    people = Enum.reject(others, &companion?(&1.name))
    missing = missing([leader.role | Enum.map(people, &(&1.role || :knight))]) -- filled

    with {:ok, pid} when pid != nil <- if(pid || missing == [], do: {:ok, pid}, else: found(key, leader, at)),
         {:ok, names} <- Party.hire(pid, missing, people) do
      if names == [] and filled == [] and missing != [] do
        Party.dismiss(pid)
        {:error, "Ninguém conseguiu chegar até aí. Tente em outro lugar."}
      else
        {:ok, names}
      end
    else
      # A full party of people needs nobody.
      {:ok, nil} -> {:ok, []}
      error -> error
    end
  end

  defp found(key, leader, at), do: GenServer.call(__MODULE__, {:found, key, leader, at})

  @doc "Whoever is missing for one of each vocation, as many as still fit."
  def missing(present), do: (@wanted -- present) |> Enum.take(max(0, @size - length(present)))

  # ---- the process

  @impl true
  def init(options) do
    :ok = Link.own_call("party")
    Process.send_after(self(), :watch, 3_000)
    saved = read(options[:file])

    {:ok,
     Map.merge(options, %{
       tactics: Map.get_lazy(options, :tactics, &tactics/0),
       # `%{leader in lower case => %{pid: _, band: number, kept: snapshot}}`
       parties: %{},
       busy: MapSet.new(),
       agreements: saved.agreements,
       # Parties that an earlier life was serving, with when they were last seen: `{snapshot, since}`.
       interrupted: for(party <- saved.parties, do: {party, Clock.now()}),
       resuming: nil,
       swept: false
     })}
  end

  @impl true
  def handle_call({:begin, key}, {pid, _}, state) do
    if key in state.busy do
      {:reply, {:error, "A party já está a caminho."}, state}
    else
      Process.monitor(pid, tag: {:asker, key})
      {:reply, :ok, %{state | busy: MapSet.put(state.busy, key)}}
    end
  end

  def handle_call({:party, key}, _, state), do: {:reply, state.parties[key][:pid], state}
  def handle_call(:all, _, state), do: {:reply, for({key, %{pid: pid}} <- state.parties, do: {key, pid}), state}

  def handle_call({:found, key, leader, at}, _, state) do
    taken = for {_, %{band: band}} <- state.parties, do: band
    free = Enum.find(0..(length(Roster.bands()) - 1), &(&1 not in taken))

    if free do
      options = [
        leader: leader,
        at: at,
        band: Enum.at(Roster.bands(), free),
        agreement: Map.get(state.agreements, key, %{}),
        tactics: state.tactics,
        tools: %{key: state.key, gateway: state.gateway, accounts: state.accounts, keeper: self()}
      ]

      {:ok, pid} = DynamicSupervisor.start_child(Agents.Hunting.Bands, {Party, options})
      Process.monitor(pid, tag: {:party, key})
      {:reply, {:ok, pid}, put_in(state.parties[key], %{pid: pid, band: free, kept: nil})}
    else
      {:reply, {:error, "Todos os companheiros estão ocupados agora. Tente de novo daqui a pouco."}, state}
    end
  end

  @impl true
  def handle_cast({:end, key}, state), do: {:noreply, %{state | busy: MapSet.delete(state.busy, key)}}

  @impl true
  def handle_info({:call, call}, state) do
    unless companion?(call["name"]) do
      Task.Supervisor.start_child(Agents.Tasks, fn -> answer(call) end)
    end

    {:noreply, state}
  end

  def handle_info({:keep, pid, kept}, state) do
    case Enum.find(state.parties, fn {_, party} -> party.pid == pid end) do
      {key, _} ->
        state = put_in(state.parties[key].kept, kept)
        {:noreply, save(put_in(state.agreements[key], kept.agreement))}

      nil ->
        {:noreply, state}
    end
  end

  # It is not to be taken up again, whatever happens on the way home.
  def handle_info({:ending, pid, kept, report}, state) do
    record(state[:diary], report)

    case Enum.find(state.parties, fn {_, party} -> party.pid == pid end) do
      {key, _} -> {:noreply, save(put_in(put_in(state.parties[key].kept, nil).agreements[key], kept.agreement))}
      nil -> {:noreply, state}
    end
  end

  def handle_info({{:party, key}, _, :process, pid, reason}, %{parties: parties} = state)
      when is_map_key(parties, key) and :erlang.map_get(:pid, :erlang.map_get(key, parties)) == pid do
    {%{kept: kept}, parties} = Map.pop!(parties, key)
    state = %{state | parties: parties}

    # Not sent home but fallen: from the beginning, with what is known of it.
    if kept do
      Logger.error("[party] #{key}: #{Exception.format_exit(reason)}")
      {:noreply, save(%{state | interrupted: [{kept, Clock.now()} | state.interrupted], swept: false})}
    else
      {:noreply, save(state)}
    end
  end

  def handle_info({{:asker, key}, _, :process, _, _}, state), do: handle_cast({:end, key}, state)

  def handle_info(:watch, state) do
    Process.send_after(self(), :watch, @watch)
    idle = state.resuming == nil and MapSet.size(state.busy) == 0

    if idle and (state.interrupted != [] or not state.swept) do
      serving = Map.keys(state.parties)

      busy =
        for {_, %{band: band}} <- state.parties, one <- Enum.at(Roster.bands(), band), do: String.downcase(one.name)

      {interrupted, swept} = {state.interrupted, state.swept}

      %{ref: ref} =
        Task.Supervisor.async_nolink(Agents.Tasks, fn -> resume(interrupted, serving, not swept && busy) end)

      {:noreply, %{state | resuming: ref}}
    else
      {:noreply, state}
    end
  end

  def handle_info({ref, result}, %{resuming: ref} = state) do
    Process.demonitor(ref, [:flush])

    case result do
      {:ok, over} -> {:noreply, save(%{state | resuming: nil, swept: true, interrupted: state.interrupted -- over})}
      _ -> {:noreply, %{state | resuming: nil}}
    end
  end

  def handle_info({:DOWN, ref, :process, _, reason}, %{resuming: ref} = state) do
    Logger.warning("[party] could not resume: #{inspect(reason)}")
    {:noreply, %{state | resuming: nil}}
  end

  def handle_info(_, state), do: {:noreply, state}

  # ---- what players ask for in the chat

  defp answer(%{"id" => id, "name" => name} = call) do
    tell(id, wish(plainly(call["wish"] || ""), call, name))
  catch
    kind, reason ->
      Logger.error("[party] #{Exception.format(kind, reason, __STACKTRACE__)}")
      tell(id, "Deu ruim ao chamar a party. Tente de novo daqui a pouco.")
  end

  defp plainly(wish), do: wish |> String.normalize(:nfd) |> String.replace(~r/[\x{300}-\x{36f}]/u, "")

  defp wish(wish, call, name) do
    # "cacar 130": the brain plays this character too, right here, until that level.
    hunt = Regex.run(~r/^(?:cacar?|auto)(?: +(\d{1,3}))?$/, wish)

    cond do
      wish =~ ~r/^(sair|dispensar|tchau|fim|off)$/ ->
        if dismiss(name), do: "Party dispensada. Valeu pela hunt!", else: "Você não tem companheiros para dispensar."

      wish =~ ~r/^(parar|para|manual)(?: +\d{1,3})?$/ ->
        if hand_over(name), do: "Pronto, o controle é seu.", else: "O piloto automático já estava desligado."

      Roster.role(call["vocation"] || "") == nil ->
        "Escolha uma vocação antes de montar uma party."

      true ->
        call(call, name, hunt)
    end
  end

  defp call(%{"id" => id, "level" => level} = call, name, hunt) do
    leader = %{id: id, name: name, role: Roster.role(call["vocation"]), level: level}
    others = for one <- call["members"] || [], do: %{name: one["name"], role: Roster.role(one["vocation"] || "")}
    unless party(name), do: tell(id, "Chamando quem falta...")

    with {:ok, names} <- complete(leader, Spot.at(call["pos"]), others) do
      cond do
        hunt ->
          autopilot(name, with([_, text] <- hunt, do: String.to_integer(text), else: (_ -> level + 10)))

        names != [] ->
          ~s|Party completa! Chegaram #{Enum.join(names, ", ")}. Combine com eles falando normal, por exemplo: "knight, vai na frente". "Tchau" dispensa.|

        true ->
          "Sua party já está completa."
      end
    else
      {:error, text} when is_binary(text) -> text
      _ -> "A party já está a caminho."
    end
  end

  defp autopilot(name, until_level) do
    case drive(name, nil, until_level) do
      {:ok, dens} ->
        ~s|Piloto automático ligado até o level #{until_level}: #{dens |> Map.keys() |> Enum.join(", ")}. "!party parar" devolve o controle.|

      {:error, :no_monsters} ->
        "Não tem monstro por perto neste andar. Vai até a hunt e chama de novo."

      {:error, reason} ->
        Logger.warning("[party] no autopilot for #{name}: #{inspect(reason)}")
        "Não consegui ligar o piloto automático aqui. Vai até a hunt e chama de novo."
    end
  end

  defp tell(id, text), do: Link.order("tell", %{id: id, text: "[Party] " <> text})

  # ---- parties of an earlier life

  # Answers with those that are over, whether they are back or not. `busy` are the
  # companions at work, or false: whoever else is in the world has nobody to follow.
  defp resume(interrupted, serving, busy) do
    with {:ok, online} when is_list(online) <- Link.order("online") do
      if busy do
        for %{"id" => id, "name" => name} <- online, companion?(name) and String.downcase(name) not in busy do
          Link.order("despawn", %{force: true}, id)
        end
      end

      {:ok, Enum.filter(interrupted, &over?(&1, online, serving))}
    end
  end

  defp over?({%{name: name, hunt: hunt} = party, since}, online, serving) do
    # Whoever was hunting on autopilot does not need a person to come back.
    id =
      if hunt,
        do: with(:ok <- Bodies.ensure(name), :ok <- Body.enter(name), do: Body.see(name)["id"], else: (_ -> nil)),
        else: Enum.find_value(online, &(&1["name"] == name && &1["id"]))

    cond do
      String.downcase(name) in serving -> true
      id == nil -> Clock.now() - since >= @comes_back
      true -> back(party, id)
    end
  end

  defp back(%{name: name, role: role, people: people, hunt: hunt}, id) do
    with {:ok, %{"level" => level} = place} <- Link.order("where", %{id: id}),
         {:ok, _} <- complete(%{id: id, name: name, role: role, level: level}, Spot.at(place), people),
         {:ok, _} <- if(hunt, do: drive(name, hunt.at, hunt.until_level, hunt.radius), else: {:ok, nil}) do
      true
    else
      {:error, reason} ->
        Logger.warning("[party] #{name} stays alone: #{inspect(reason)}")
        true
    end
  end

  # ---- the disk, in the words of the TypeScript gateway

  defp read(nil), do: %{parties: [], agreements: %{}}

  defp read(file) do
    with {:ok, text} <- File.read(file),
         {:ok, %{"parties" => parties, "agreements" => agreements}} <- JSON.decode(text) do
      %{
        parties: for(party <- parties, role = role(party["role"]), do: party(party, role)),
        agreements: Map.new(agreements, fn {key, agreement} -> {key, Talks.from_json(agreement)} end)
      }
    else
      {:error, :enoent} ->
        read(nil)

      problem ->
        Logger.warning("[party] ignoring #{file}: #{inspect(problem)}")
        read(nil)
    end
  end

  defp party(party, role) do
    hunt =
      with %{"at" => at, "radius" => radius, "untilLevel" => level} <- party["hunt"],
           do: %{at: Spot.at(at), radius: radius, until_level: level}

    people = for %{"name" => name} = one <- party["people"] || [], do: %{name: name, role: role(one["role"])}
    %{name: party["name"], role: role, people: people, hunt: hunt, agreement: %{}}
  end

  defp role(name), do: Enum.find([:monk | @wanted], &(Atom.to_string(&1) == name))

  defp save(%{file: file} = state) when file != nil do
    kept =
      for({_, %{kept: kept}} when kept != nil <- state.parties, do: kept) ++ Enum.map(state.interrupted, &elem(&1, 0))

    parties =
      for %{name: name, role: role, people: people, hunt: hunt} <- kept do
        hunt = hunt && %{at: Spot.json(hunt.at), radius: hunt.radius, untilLevel: hunt.until_level}
        %{name: name, role: role, people: people, hunt: hunt}
      end

    agreements = Map.new(state.agreements, fn {key, agreement} -> {key, Talks.to_json(agreement)} end)
    # Whole or not at all.
    File.write!(file <> ".new", JSON.encode!(%{parties: parties, agreements: agreements}))
    File.rename!(file <> ".new", file)
    state
  end

  defp save(state), do: state

  defp record(nil, _), do: :ok

  defp record(diary, report) do
    line = JSON.encode!(Map.put(report, :at, DateTime.to_iso8601(DateTime.utc_now())))

    with {:error, reason} <- File.write(diary, line <> "\n", [:append]),
         do: Logger.warning("[party] no diary: #{reason}")
  end

  # ---- habits

  @doc "The habits that were trained, as the training wrote them, kept inside their limits."
  def tactics do
    file = Application.app_dir(:canary_agents, "priv/tactics.json")

    with {:ok, text} <- File.read(file), {:ok, %{"any" => any, "hunts" => hunts}} <- JSON.decode(text) do
      %{any: Params.within(any), hunts: Map.new(hunts, fn {name, params} -> {name, Params.within(params)} end)}
    else
      _ -> %{any: Params.start(), hunts: %{}}
    end
  end
end
