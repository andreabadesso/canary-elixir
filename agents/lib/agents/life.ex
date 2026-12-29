defmodule Agents.Life do
  @moduledoc """
  One synthetic player. Hunting is a fixed course and costs nothing; the model is asked
  only when a person talks to the character, who then stops to chat.
  """
  use GenServer
  require Logger

  alias Agents.{
    Acts,
    Arms,
    Audience,
    Body,
    Cast,
    Clock,
    Club,
    Deadly,
    Follow,
    Guide,
    Hunt,
    Link,
    Memory,
    Model,
    Outfit,
    Spear,
    Spot,
    Talk,
    Tidy,
    Walk
  }

  @beat 2_000
  # One at a time, so the world does not receive everybody in the same second.
  @arrival 4_000
  # How long the character waits for the next line before going back to hunt.
  @chat 60_000
  @follow 20 * 60_000
  @hunt_minutes 30
  @furthest_hunt 300
  @talk_ends 10 * 60_000
  @talks_kept 20
  @nowhere_to_hunt 5 * 60_000
  @rest 45_000
  @longest_rest 10 * 60_000
  # Whoever has nothing left and no money gets new things so often, without having to die for them.
  @relief 20 * 60_000
  @in_town 80
  # Two walks that end so close to each other were blocked by the same thing.
  @same_place 3
  # What ends sooner came to nothing.
  @no_hunt 10_000
  # Whoever is on the same tile for so long is stuck, whatever it believes to be doing.
  @rooted 10 * 60_000

  @doc "`place` counts from 0; whoever does not play (`plays: false`) only goes home when found in the world."
  def start_link(options), do: GenServer.start_link(__MODULE__, options)

  @doc """
  How long to rest after so many hunts in a row that came to nothing: what stopped them
  is still there two seconds later.
  """
  def rest_after(0), do: 0
  def rest_after(failures), do: min(@longest_rest, @rest * 2 ** min(failures - 1, 10))

  # Killed at once, and what it was doing with it: the next life begins with the character as it stands.
  def child_spec(options), do: %{id: __MODULE__, start: {__MODULE__, :start_link, [options]}, shutdown: :brutal_kill}

  @impl true
  def init(options) do
    Process.flag(:trap_exit, true)
    send(self(), :beat)
    Body.reflexes(options[:persona].name, %{strike: true})
    now = Clock.now()

    {:ok,
     Map.merge(Map.new(options), %{
       name: options[:persona].name,
       id: nil,
       memory: nil,
       # The last event it knows of.
       seen: 0,
       # When it comes into the world, unless it is there already.
       arrives: now + options[:place] * @arrival,
       # What it is doing: {:hunt | :chat | :follow | :flee, pid}, and since when.
       routine: nil,
       began: now,
       failures: 0,
       # Its deaths when the world last gave it what it needs.
       provided: nil,
       provided_at: now,
       # Where the last hunt was blocked.
       blocked: nil,
       # Where it hunted last, and its deaths when it went there.
       last_hunt: nil,
       rest_until: now,
       # While in the future, it stays with the person it is talking to.
       chat_until: now,
       follow_until: now,
       talks: [],
       trouble: nil
     })}
  end

  @impl true
  def handle_info(:beat, state) do
    {trouble, state} =
      case beat(state) do
        {:error, reason} -> {reason, state}
        state -> {nil, state}
      end

    if trouble && trouble != state.trouble, do: Logger.warning("[players] #{state.name}: #{trouble}")
    Process.send_after(self(), :beat, @beat)
    {:noreply, %{state | trouble: trouble}}
  end

  def handle_info({:EXIT, pid, reason}, %{routine: {_, pid}} = state), do: {:noreply, ended(state, reason)}
  def handle_info(_, state), do: {:noreply, state}

  @doc """
  For `Agents.Upgrade`: what it is doing would go on with the old code, so the same hunt
  again, for the time that is left. To follow somebody or to flee does not take long.
  """
  def renew(%{routine: {:hunt, _}, last_hunt: {at, _}} = state) do
    minutes = @hunt_minutes - div(Clock.now() - state.began, 60_000)

    if minutes < 1,
      do: stop(state),
      else: Map.merge(go_hunting(state, at, minutes), Map.take(state, [:last_hunt, :began, :failures]))
  end

  def renew(%{name: name, routine: {:chat, _}} = state), do: start(state, :chat, fn -> stand_guard(name) end)
  def renew(state), do: state

  defp ended(%{routine: {what, _}} = state, reason) do
    Body.busy(state.name, nil)
    state = %{state | routine: nil}

    case reason do
      # Surrounded: the next flight begins with new things.
      reason when what == :flee and reason in [:blocked, :no_way] ->
        %{state | failures: state.failures + 1}

      _ when what == :flee ->
        state

      # Not to that place again, and not a moment longer beside such a monster.
      {:helpless, monster} ->
        Logger.info("[players] #{state.name} has nothing that hurts a #{monster}")
        state |> avoid() |> rest() |> start(:flee, fn -> flee(state.name) end)

      :too_dangerous ->
        Logger.info("[players] #{state.name} turned back on the way to a hunt")
        state |> avoid() |> rest() |> start(:flee, fn -> flee(state.name) end)

      # Every walk of this hunt ended at the same place.
      :stuck ->
        Logger.info("[players] #{state.name} gets no further and hunts elsewhere")
        state |> avoid() |> rest()

      :blocked ->
        blocked(state)

      stopped when stopped in [:shutdown, :killed, {:shutdown, :gone}] ->
        %{state | failures: 0}

      :normal ->
        if Clock.now() - state.began < @no_hunt do
          Logger.info("[players] #{state.name} ended #{what} at once")
          rest(state)
        else
          %{state | failures: 0}
        end

      reason ->
        if away?(reason) do
          %{state | failures: 0}
        else
          Logger.info("[players] #{state.name} could not #{what}: #{Exception.format_exit(reason)}")
          rest(state)
        end
    end
  end

  # Once may have been somebody passing by; twice it is time for another choice.
  defp blocked(state) do
    here = with %{"pos" => pos} <- Body.state(state.name), do: Spot.at(pos)
    again? = here && state.blocked && Spot.distance(here, state.blocked) <= @same_place
    state = rest(%{state | blocked: here})
    if again?, do: avoid(state), else: state
  end

  # An order was refused because the character just died; the news of it comes later.
  defp away?(reason), do: is_binary(reason) and String.ends_with?(reason, "is not in the world")

  defp avoid(%{last_hunt: {at, _}} = state),
    do: remember(%{state | last_hunt: nil}, %{state.memory | deadly: Deadly.add(state.memory.deadly, at, Clock.wall())})

  defp avoid(state), do: state

  defp rest(%{failures: failures} = state),
    do: %{state | failures: failures + 1, rest_until: Clock.now() + rest_after(failures + 1)}

  # ---- every couple of seconds: the state after it, or `{:error, reason}`

  defp beat(state) do
    state = settle(state)
    present = Body.state(state.name)
    awake? = state.plays and (Cast.awake?(state.persona, state.hour.()) or Clock.now() < state.chat_until)

    cond do
      # One after the other, but whoever stands among monsters cannot wait.
      present == nil and Clock.now() < state.arrives ->
        state

      state.plays and state.id == nil ->
        with %{} = state <- know(state), do: beat(state)

      awake? ->
        with :ok <- Body.enter(state.name),
             do: live(if(present, do: state, else: %{state | seen: Body.last(state.name)}))

      present && (present["pz"] || (!fighting?(present) && !Acts.foe(present, 20))) ->
        with {:ok, _} <- Body.leave(state.name, false), do: state

      # Nobody may leave during a fight or beside a monster, and in the middle of a hunt that
      # does not end by itself.
      present != nil and (doing?(state, :hunt) or (state.routine == nil and Clock.now() >= state.rest_until)) ->
        escape(state)

      true ->
        state
    end
  catch
    # Died, or the world went away, in the middle of something.
    :exit, {:shutdown, :gone} -> state
  end

  # What it did may have ended without a word: this says how, or nothing when that was
  # heard while the character died.
  defp settle(%{routine: {_, pid}} = state) do
    if Process.alive?(pid) do
      state
    else
      receive do: ({:EXIT, ^pid, reason} -> ended(state, reason)), after: (100 -> %{state | routine: nil})
    end
  end

  defp settle(state), do: state

  # Who it is. The name is taken at the start, before somebody else signs up with it.
  defp know(%{persona: persona, accounts: accounts} = state) do
    id = accounts.player(persona, Cast.login(persona.name))
    %{state | id: id, memory: Memory.read(accounts.memory(id))}
  rescue
    error in [MyXQL.Error, DBConnection.ConnectionError] -> {:error, Exception.message(error)}
  end

  defp live(%{name: name} = state) do
    me = Body.see(name)
    news = Body.since(name, state.seen)
    state = %{state | seen: Enum.max([state.seen | Enum.map(news, & &1.seq)])}
    if me["trade"], do: Acts.act(name, "closeTrade", %{}, 700)
    lines = Enum.filter(news, &for_me?(&1, me))
    now = Clock.now()

    rooted? = rooted?(me, now)

    cond do
      lines != [] -> converse(state, me, lines)
      now < state.chat_until -> state
      rooted? and not doing?(state, :follow) -> state |> tell_rooted(now) |> stop() |> hunt()
      doing?(state, :chat) or (doing?(state, :follow) and now > state.follow_until) -> state |> stop() |> hunt()
      state.routine == nil and Hunt.helpless(me) != nil -> escape(state)
      state.routine != nil or now < state.rest_until -> state
      true -> hunt(state)
    end
  end

  # Since when it is on this tile is no part of the state: a new build can begin with it.
  defp rooted?(me, now) do
    here = Spot.at(me["pos"])

    {there, since} = Process.get(:stands, {nil, now})
    rooted? = there == here and now - since >= @rooted
    if there != here or rooted?, do: Process.put(:stands, {here, now})
    rooted?
  end

  defp tell_rooted(state, now) do
    doing =
      case state.routine do
        nil ->
          "nothing, resting #{max(0, div(state.rest_until - now, 1000))} s after #{state.failures} failures"

        {what, pid} ->
          stack = with {_, stack} <- Process.info(pid, :current_stacktrace), do: stack
          where = for {module, name, arity, _} <- stack || [], do: Exception.format_mfa(module, name, arity)
          "#{what} for #{div(now - state.began, 1000)} s, in #{Enum.join(where, " < ")}"
      end

    Logger.warning("[players] #{state.name} stood on one tile for #{div(@rooted, 60_000)} minutes, doing #{doing}")
    state
  end

  # The world lets nobody leave for a minute after a blow, whatever is in sight by then.
  defp fighting?(me), do: "in_fight" in me["conditions"]

  defp escape(%{name: name} = state) do
    state = if state.failures > 1, do: provide(state), else: state
    start(state, :flee, fn -> flee(name) end)
  end

  defp for_me?(%{type: :private, from: from}, me), do: from != me["name"] and not synthetic?(from)

  defp for_me?(%{type: :heard, from: from, text: text}, me) do
    players = for %{"kind" => "player"} = one <- me["creatures"], do: {one["name"], Spot.at(one)}
    speaker = with {_, at} <- List.keyfind(players, from, 0), do: at
    others = for {name, _} = one <- players, synthetic?(name), do: one
    not synthetic?(from) and Talk.for_me?(me["name"], text, speaker, others, Spot.at(me["pos"]))
  end

  defp for_me?(_, _), do: false

  defp synthetic?(name), do: name in Cast.names() or String.downcase(name) in Audience.companions()

  # ---- one thing at a time, in a process that ends with this one

  defp doing?(state, what), do: match?({^what, _}, state.routine)

  defp start(state, what, run) do
    state = stop(state)

    pid =
      spawn_link(fn ->
        with {:error, reason} <- run.(), do: exit(reason)
      end)

    Body.busy(state.name, what)
    %{state | routine: {what, pid}, began: Clock.now()}
  end

  defp stop(%{routine: nil} = state), do: state

  defp stop(%{routine: {_, pid}} = state) do
    Process.exit(pid, :kill)
    receive do: ({:EXIT, ^pid, _} -> :ok)
    Body.busy(state.name, nil)
    Acts.stop(state.name)
    %{state | routine: nil, failures: 0}
  end

  defp hunt(state) do
    state = provide(state)
    me = Club.put_away(state.name, Body.look_in_bags(state.name))
    deadly = Deadly.recent(state.memory.deadly ++ deadly(state.last_hunt, me["deaths"]), Clock.wall())
    {hunts, deadly} = me |> Guide.hunts(Deadly.wanted(deadly), @furthest_hunt) |> Deadly.safe(deadly)
    state = remember(%{state | last_hunt: nil}, %{state.memory | deadly: deadly})

    destitute? = Outfit.destitute?(me)
    defenceless? = destitute? and (Club.spent?(me) or me["hp"] < me["maxHp"] / 2)

    case if(destitute?, do: easiest(hunts), else: Deadly.choose(hunts, deadly, state.place)) do
      nil ->
        Logger.info("[players] #{state.name} finds nothing to hunt")
        %{state | rest_until: Clock.now() + @nowhere_to_hunt}

      # To the temple, until there are new things.
      _ when defenceless? ->
        Logger.info("[players] #{state.name} has nothing left to hunt with")
        state = start(state, :flee, fn -> with :ok <- flee(state.name), do: sell(state.name) end)
        %{state | rest_until: Clock.now() + @nowhere_to_hunt}

      %{at: at} ->
        %{go_hunting(state, at, @hunt_minutes) | last_hunt: {at, me["deaths"]}}
    end
  end

  defp easiest(hunts), do: Enum.min_by(hunts, & &1.exp, fn -> nil end)

  defp go_hunting(%{name: name} = state, at, minutes) do
    spells = Cast.spells(state.persona.vocation)
    start(state, :hunt, fn -> Hunt.run(name, at, minutes, spells) end)
  end

  # The last hunting ground, if the character died since it went there.
  defp deadly({at, before}, deaths) when deaths > before, do: Deadly.add([], at, Clock.wall())
  defp deadly(_, _), do: []

  @bag "bag"

  # On arrival and after every death, until the world says yes: without weapon, rope or shovel there is no hunt.
  # And for whoever has nothing left, as he would only have to die to get it: without money
  # to change that, or with some that he cannot get to a shop.
  defp provide(state) do
    me = Body.look_in_bags(state.name)
    # The bag of the first day has eight slots. Full of loot it has none left for potions.
    if @bag in me["worn"], do: Link.order("provide", %{id: me["id"], gear: Outfit.pack(), bag: []})
    lost? = Outfit.destitute?(me) or (state.failures > 0 and (Arms.empty?(me) or Club.spent?(me)))
    relief? = lost? and Clock.now() - state.provided_at >= @relief
    if me["deaths"] == state.provided and not relief?, do: state, else: provide(state, me)
  end

  defp provide(%{name: name, persona: %{vocation: vocation}} = state, %{
         "id" => id,
         "level" => level,
         "deaths" => deaths
       }) do
    # In a full bag there is no place for them.
    %{"carried" => carried} = Tidy.tidy(name)
    things = %{id: id, gear: Outfit.gear(vocation, level), bag: Outfit.bag(vocation, level, carried)}

    case Link.order("provide", things) do
      {:error, reason} ->
        Logger.warning("[players] #{name} goes without new things: #{reason}")
        # The next hunt asks for them again.
        state

      _ ->
        %{state | provided: deaths, provided_at: Clock.now()}
    end
  end

  # To the temple, where nobody fights.
  defp flee(name) do
    # Something may stand in the way.
    Club.take_up(name)
    Spear.take_up(name, Body.look_in_bags(name))
    with {_, _, _} = temple <- Guide.temple(Body.see(name)["town"]), do: Walk.to(name, temple, reach: 2, fleeing: true)
  end

  # A hundred empty flasks buy the mana potions of the next hunt. Only in town: whoever
  # has nothing does not go past monsters for it.
  defp sell(name), do: Hunt.sell_loot(name, Body.look_in_bags(name)["worn"], @in_town)

  # Stands still, but does not let a monster eat it in the middle of a sentence.
  defp stand_guard(name) do
    me = Body.see(name)
    with %{} = foe <- Acts.foe(me, 2), do: Acts.turn_on(name, me, foe)
    Process.sleep(500)
    stand_guard(name)
  end

  # ---- talking

  # Stops first and thinks later: nobody likes talking to somebody's back.
  defp converse(%{name: name} = state, me, lines) do
    %{from: person, type: type} = List.last(lines)
    said = for %{from: ^person, text: text} <- lines, do: text

    state =
      if doing?(state, :chat) or (doing?(state, :follow) and Clock.now() < state.follow_until),
        do: state,
        else: start(state, :chat, fn -> stand_guard(name) end)

    talk = earlier(state, person) ++ Enum.map(said, &"#{person}: #{&1}")
    prompt = Talk.prompt(me, Clock.local(), person, state.memory, talk)
    decision = Talk.decision(Model.ask(Talk.system(state.persona), prompt, state) || without_words(talk))
    words = Talk.lines(look_up(decision, me, person, said, talk, state) || decision.say)
    speak(name, words, if(type == :private, do: person))

    talk = if words == [], do: talk, else: talk ++ ["#{name}: #{Enum.join(words, " ")}"]
    talks = List.keydelete(state.talks, person, 0) ++ [{person, Talk.recent(talk), Clock.now()}]

    %{state | talks: Enum.take(talks, -@talks_kept), chat_until: Clock.now() + @chat}
    |> keep(person, decision)
    |> carry_out(decision.do, person)
  end

  defp earlier(state, person) do
    case List.keyfind(state.talks, person, 0) do
      {_, lines, at} -> if Clock.now() - at < @talk_ends, do: lines, else: []
      nil -> []
    end
  end

  defp without_words([_]), do: %{"say" => "opa! to meio enrolado aqui, ja falo contigo"}
  defp without_words(_), do: %{}

  defp look_up(%{lookup: [], way: nil}, _, _, _, _, _), do: nil

  defp look_up(decision, me, person, said, talk, state) do
    asker = Enum.find(me["creatures"], %{}, &(&1["name"] == person))

    question = %{
      question: Enum.join(said, " "),
      lookups: decision.lookup,
      asker: %{name: person, level: asker["level"] || me["level"], vocation: asker["vocation"] || "", pos: me["pos"]},
      talk: Enum.drop(talk, -1),
      to: decision.way
    }

    Model.look_up(question, state) || decision.say || "essa eu nao sei, mano"
  end

  defp speak(_, [], _), do: :ok

  defp speak(name, [first | rest] = words, to) do
    # The time it takes to type.
    Process.sleep(400 + min(120, words |> Enum.join(" ") |> String.length()) * 25)
    Acts.say(name, first, to)

    for line <- rest do
      Process.sleep(1_500)
      Acts.say(name, line, to)
    end
  end

  defp keep(state, _, %{remember: nil, about_player: nil}), do: state

  defp keep(state, person, decision), do: remember(state, Memory.add(state.memory, person, decision))

  defp remember(%{memory: memory} = state, memory), do: state

  defp remember(state, memory) do
    write(state, memory)
    %{state | memory: memory}
  end

  defp write(state, memory) do
    state.accounts.remember(state.id, Memory.write(memory))
  rescue
    error in [MyXQL.Error, DBConnection.ConnectionError] ->
      Logger.warning("[players] #{state.name} will forget: #{Exception.message(error)}")
  end

  defp carry_out(state, "follow", person) do
    spells = Cast.spells(state.persona.vocation)
    state = start(state, :follow, fn -> Follow.run(state.name, person, spells) end)
    # Dying beside somebody says nothing about the hunting ground.
    %{state | follow_until: Clock.now() + @follow, last_hunt: nil}
  end

  # Goodbye was said: the next beat finds nobody to wait for.
  defp carry_out(state, "hunt", _), do: %{stop(state) | chat_until: Clock.now(), follow_until: Clock.now()}

  defp carry_out(state, wish, person) do
    action = %{"join_party" => "join", "invite_party" => "invite"}[wish]

    with true <- action != nil,
         {:error, reason} <- Acts.party(state.name, action, person),
         do: Logger.info("[players] #{state.name} could not #{action} the party of #{person}: #{reason}")

    state
  end
end
