defmodule Agents.LifeTest do
  use ExUnit.Case
  import Eventually
  require Logger
  import ExUnit.CaptureLog
  alias Agents.{Body, Memory}

  @zeca "Zeca Trovao"
  setup_all do: FakeAtlas.share()

  # One player who is always awake, unless the test says otherwise.
  defp field(options \\ [], ask \\ fn _ -> %{answer: %{say: "Opa, blz?", do: "chat"}} end) do
    audience = Keyword.get(options, :audience, fn _ -> %{companions: ["bento ajudante"], watched: true} end)

    gateway =
      FakeGateway.start(%{
        "bridge" => fn _ -> %{commands: []} end,
        "ask" => ask,
        "sage" => options[:sage],
        "audience" => audience
      })

    start_supervised!({FakeAccounts, options[:notes] || %{}})
    settings = [players: Keyword.get(options, :players, 1), hour: options[:hour] || fn -> 12 end]
    children = Agents.Application.children("k", gateway.url, FakeAccounts, settings)
    start_supervised!(%{id: :service, start: {Supervisor, :start_link, [children, [strategy: :rest_for_one]]}})
    rats = for id <- 1..40, do: FakeWorld.rat(id, {112 + rem(id, 6), 100 + rem(id, 7)})
    %{gateway: gateway, world: start_supervised!({FakeWorld, [creatures: rats] ++ options})}
  end

  defp here?(world), do: FakeWorld.body(world, @zeca) != nil
  defp exp(world), do: FakeWorld.body(world, @zeca)["exp"]

  # Ana stays next to him, wherever he goes.
  defp ana(world) do
    ana = Map.put(FakeWorld.person("Ana", {0, 0}), "beside", @zeca)
    FakeWorld.change(world, &%{&1 | creatures: [ana | &1.creatures]})
  end

  # Here, and past the look around with which he begins.
  defp arrived(world), do: until("the arrival", fn -> here?(world) and FakeWorld.did(world, "walk") != [] end)

  defp hunting(world) do
    until("the arrival", fn -> here?(world) end)
    until("a kill", 20_000, fn -> exp(world) > 1_000 end)
  end

  defp words(world),
    do:
      for(
        %{"text" => text} = said <- FakeWorld.said(world),
        text not in ["exori ico", "exura ico"],
        do: {text, said["to"]}
      )

  test "comes, hunts, stops for whoever talks to him, and goes back to hunt" do
    test = self()

    %{world: world, gateway: gateway} =
      field([], fn %{"system" => system, "prompt" => prompt} ->
        send(test, {:asked, system, prompt})
        %{answer: %{say: "Falou!", do: "hunt", remember: "conheci a Ana", about_player: "simpática"}}
      end)

    hunting(world)
    ana(world)
    FakeWorld.says(world, "Ana", "oi, tudo bem?")
    assert_receive {:asked, system, prompt}, 5_000

    assert system =~ "Você é Zeca Trovao, knight, jogador de Tibia" and
             system =~ "Caso contrário \"\".\nchat continua a conversa"

    assert prompt =~ "Você ainda não conhece Ana.\nConversa:\nAna: oi, tudo bem?"
    before = exp(world)
    until("the answer", fn -> {"Falou!", nil} in words(world) end)
    until("the note", fn -> FakeAccounts.memory(@zeca) end)

    assert Memory.read(FakeAccounts.memory(@zeca)) == %{
             Memory.new()
             | diary: ["conheci a Ana"],
               people: [{"Ana", "simpática"}]
           }

    until("the hunt after it", 20_000, fn -> exp(world) > before end)

    # The page of the gateway saw it all, and the gateway never heard of him over the bridge.
    until("spectators", fn -> Enum.any?(FakeGateway.heard(gateway, "audience"), &(&1["feed"] != [])) end)
    told = FakeGateway.heard(gateway, "audience")

    assert Enum.any?(told, fn %{"players" => players} ->
             match?([%{"name" => @zeca, "where" => _, "routines" => ["hunt"]}], players)
           end)

    assert for(%{"feed" => feed} <- told, item <- feed, do: item["text"]) |> Enum.all?(&(&1 == "Falou!"))
    assert Enum.all?(FakeGateway.heard(gateway), &(Map.get(&1, "states", []) == [] and &1["events"] == []))
  end

  test "answers in private what was said in private, and says so to nobody else" do
    %{world: world, gateway: gateway} = field()
    arrived(world)
    FakeWorld.happens(world, @zeca, %{"kind" => "private", "author" => "Bia", "text" => "psiu"})
    until("the answer", fn -> {"Opa, blz?", "Bia"} in words(world) end)
    Process.sleep(700)
    assert Enum.all?(FakeGateway.heard(gateway, "audience"), &(&1["feed"] == []))
  end

  test "talks to no other synthetic player, nor to a companion" do
    %{world: world, gateway: gateway} = field()
    arrived(world)
    until("the names", fn -> Agents.Audience.companions() != [] end)

    for author <- ["Luma Rasante", "Bento Ajudante"],
        do: FakeWorld.happens(world, @zeca, %{"kind" => "private", "author" => author, "text" => "oi"})

    Process.sleep(3_000)
    assert FakeGateway.heard(gateway, "ask") == []
  end

  test "follows whoever asks for it and fights at their side" do
    %{world: world} = field([], fn _ -> %{answer: %{say: "bora", do: "follow"}} end)
    hunting(world)
    ana(world)
    FakeWorld.says(world, "Ana", "vem comigo")
    until("the answer", fn -> {"bora", nil} in words(world) end)
    %{"x" => x, "y" => y} = FakeWorld.body(world, @zeca)["pos"]

    beside? = fn at ->
      max(abs(FakeWorld.body(world, @zeca)["pos"]["x"] - at), abs(FakeWorld.body(world, @zeca)["pos"]["y"] - y)) <= 2
    end

    FakeWorld.change(world, &%{&1 | creatures: [FakeWorld.person("Ana", {x - 6, y})]})
    until("him next to her", 15_000, fn -> beside?.(x - 6) end)
    before = exp(world)
    FakeWorld.change(world, &%{&1 | creatures: [FakeWorld.rat(99, {x - 12, y}) | &1.creatures]})
    Process.sleep(1_500)
    assert exp(world) == before
    FakeWorld.change(world, &%{&1 | creatures: [FakeWorld.person("Ana", {x - 11, y}), FakeWorld.rat(99, {x - 12, y})]})
    until("a kill", 15_000, fn -> exp(world) > before end)
  end

  test "joins a party when the model says so" do
    %{world: world} = field([], fn _ -> %{answer: %{say: "aceito", do: "join_party"}} end)
    arrived(world)
    ana(world)
    FakeWorld.says(world, "Ana", "entra na pt")

    until("the party", fn ->
      match?([%{"args" => %{"action" => "join", "target" => 900}}], FakeWorld.did(world, "party"))
    end)
  end

  test "asks who knows the wiki, with the place and the talk" do
    test = self()

    sage = fn question ->
      send(test, question)
      %{answer: "Vai pro norte. !bless"}
    end

    %{world: world} =
      field([sage: sage], fn _ -> %{answer: %{say: "", lookup: ["rat hunting places"], way: "Edron"}} end)

    arrived(world)
    ana(world)
    FakeWorld.says(world, "Ana", "onde tem rato?")

    assert_receive %{
                     "key" => "k",
                     "question" => "onde tem rato?",
                     "lookups" => ["rat hunting places"],
                     "to" => "Edron",
                     "asker" => asker
                   },
                   5_000

    assert %{"name" => "Ana", "level" => 40, "pos" => %{"z" => 7}} = asker
    until("the answer", fn -> {"Vai pro norte. !bless", nil} in words(world) end)
  end

  for {what, answer} <- [magic: "Exura Gran", command: "!bencao", nothing: ""] do
    test "an answer that is #{what} is not said" do
      %{world: world, gateway: gateway} = field([], fn _ -> %{answer: %{say: unquote(answer)}} end)
      arrived(world)
      ana(world)
      FakeWorld.says(world, "Ana", "oi")
      until("the question", fn -> FakeGateway.heard(gateway, "ask") != [] end)
      Process.sleep(4_000)
      assert words(world) == []
    end
  end

  test "without a model there is a word for the first line and silence for the next" do
    %{world: world, gateway: gateway} = field([], fn _ -> %{answer: nil} end)
    arrived(world)
    ana(world)
    FakeWorld.says(world, "Ana", "oi")
    until("a word", fn -> words(world) == [{"opa! to meio enrolado aqui, ja falo contigo", nil}] end)
    FakeWorld.says(world, "Ana", "e ai?")
    until("the second question", fn -> length(FakeGateway.heard(gateway, "ask")) == 2 end)
    Process.sleep(3_500)
    assert length(words(world)) == 1
  end

  test "refuses what is offered to him in a trade" do
    %{world: world} = field()
    arrived(world)
    FakeWorld.happens(world, @zeca, %{"kind" => "trade", "type" => 2, "author" => "Ana", "text" => "a sword"})
    until("the refusal", fn -> FakeWorld.did(world, "closeTrade") != [] end)
    assert FakeWorld.did(world, "acceptTrade") == []
  end

  test "comes back after dying, and after a restart of the world" do
    %{world: world} = field()
    hunting(world)
    # Everybody gets what a hunt needs on arrival, and again after a death.
    assert [%{"args" => %{"gear" => %{"left" => 3316}, "bag" => [%{"id" => 3003, "count" => 1} | _]}}] =
             FakeWorld.did(world, "provide")

    FakeWorld.die(world, @zeca)
    until("him again", fn -> length(FakeWorld.did(world, "spawn")) == 2 end)
    until("new things", fn -> length(FakeWorld.did(world, "provide")) == 2 end)
    FakeWorld.restart(world)
    until("him once more", fn -> length(FakeWorld.did(world, "spawn")) == 3 end)
    hunting(world)
  end

  test "asks for new things with every hunt until the world says yes" do
    %{world: world} = field(answers: %{"provide" => fn _ -> {:error, "the game world restarted"} end})
    asked = fn -> length(FakeWorld.did(world, "provide")) end
    hunts = fn -> length(FakeWorld.did(world, "walk")) end
    # Every hunt ends at once, and the next one begins without a rest.
    FakeWorld.change(world, &%{&1 | stuck: "character is not in the world"})
    until("asking again", 30_000, fn -> asked.() >= 2 end)
    FakeWorld.answers(world, "provide", fn _ -> true end)
    before = asked.()
    until("the things", 30_000, fn -> asked.() > before end)
    # Once is enough.
    {asked_by_then, hunts_by_then} = {asked.(), hunts.()}
    until("two more hunts", 30_000, fn -> hunts.() >= hunts_by_then + 2 end)
    assert asked.() == asked_by_then
  end

  test "rests longer and longer after hunts that come to nothing" do
    %{world: world} = field()
    until("the arrival", fn -> here?(world) end)
    [{_, zeca, _, _}] = for {@zeca, _, _, _} = child <- Supervisor.which_children(Agents.Players), do: child
    [life] = for {Agents.Life, pid, _, _} <- Supervisor.which_children(zeca), do: pid
    # Nobody can walk, so every hunt fails at once.
    FakeWorld.change(world, &%{&1 | stuck: true})
    until("the first rest", 30_000, fn -> :sys.get_state(life).failures == 1 end)
    rest = fn -> :sys.get_state(life).rest_until - Agents.Clock.now() end
    assert rest.() in 40_000..45_000
    :sys.replace_state(life, &%{&1 | rest_until: Agents.Clock.now()})
    until("the second rest", 30_000, fn -> :sys.get_state(life).failures == 2 end)
    assert rest.() in 85_000..90_000
  end

  test "does not rest after a hunt that ended because he died" do
    %{world: world} = field()
    until("the arrival", fn -> here?(world) end)
    [{_, zeca, _, _}] = for {@zeca, _, _, _} = child <- Supervisor.which_children(Agents.Players), do: child
    [life] = for {Agents.Life, pid, _, _} <- Supervisor.which_children(zeca), do: pid
    FakeWorld.change(world, &%{&1 | stuck: "character is not in the world"})
    hunts = fn -> length(FakeWorld.did(world, "walk")) end
    until("three hunts, one right after the other", 30_000, fn -> hunts.() >= 3 end)
    assert %{failures: 0, rest_until: rest} = :sys.get_state(life)
    assert rest <= Agents.Clock.now()
  end

  test "with new code the same hunt goes on in another process, for the time that is left" do
    %{world: world} = field()
    hunting(world)
    {_, both, _, _} = List.keyfind(Supervisor.which_children(Agents.Players), @zeca, 0)
    {_, life, _, _} = List.keyfind(Supervisor.which_children(both), Agents.Life, 0)
    %{routine: {:hunt, old}} = before = :sys.get_state(life)
    renewed = :sys.replace_state(life, &Agents.Life.renew/1)
    assert {:hunt, new} = renewed.routine
    assert new != old and not Process.alive?(old) and Process.alive?(new)
    assert Map.delete(renewed, :routine) == Map.delete(before, :routine)
    kills = exp(world)
    until("the next kill", 20_000, fn -> exp(world) > kills end)
    assert match?({:hunt, ^new}, :sys.get_state(life).routine)
    # Nothing is left of the time: it ends, and the next beat finds something else to do.
    late = Map.update!(renewed, :began, &(&1 - 40 * 60_000))
    assert :sys.replace_state(life, fn _ -> Agents.Life.renew(late) end).routine == nil
  end

  test "one who falls starts again with what he remembers, and the others go on" do
    test = self()
    notes = %{@zeca => ~s({"diary":["ontem"],"people":{"Ana":"velha amiga"}})}

    %{world: world, gateway: gateway} =
      field([players: 2, notes: notes], fn %{"prompt" => prompt} ->
        send(test, prompt)
        %{answer: nil}
      end)

    until("both", 15_000, fn -> here?(world) and FakeWorld.body(world, "Luma Rasante") end)
    [{luma, _}] = Registry.lookup(Agents.Names, "Luma Rasante")
    [{zeca, _}] = Registry.lookup(Agents.Names, @zeca)
    Process.exit(zeca, :kill)

    until("a new body", fn ->
      match?([{pid, _}] when pid != zeca, Registry.lookup(Agents.Names, @zeca)) and Body.state(@zeca)
    end)

    # From where he stands, in the middle of the rats.
    id = FakeWorld.body(world, @zeca)["id"]
    hunts = fn -> Enum.count(FakeWorld.orders(world), &(&1["player"] == id and &1["op"] in ["walk", "attack"])) end
    before = hunts.()
    until("him hunting again", fn -> hunts.() > before + 1 end)
    assert [{^luma, _}] = Registry.lookup(Agents.Names, "Luma Rasante")
    ana(world)
    FakeWorld.says(world, "Ana", "zeca, lembra de mim?")
    assert_receive prompt, 10_000
    assert prompt =~ "O que você acha de Ana: velha amiga.\nLembranças:\n- ontem"
    assert Enum.all?(FakeGateway.heard(gateway), &(Map.get(&1, "states", []) == []))
  end

  # Of `Agents.Life`, for one of them.
  defp life do
    [{_, zeca, _, _}] = for {@zeca, _, _, _} = child <- Supervisor.which_children(Agents.Players), do: child
    [life] = for {Agents.Life, pid, _, _} <- Supervisor.which_children(zeca), do: pid
    life
  end

  test "knows the places to stay away from after a restart of the service, too" do
    {:ok, hour} = Agent.start_link(fn -> 12 end)
    %{world: world} = field(hour: fn -> Agent.get(hour, & &1) end)
    hunting(world)
    %{last_hunt: {at, _}, routine: {:hunt, hunt}} = :sys.get_state(life())
    Process.exit(hunt, :too_dangerous)
    # What made him turn back is still around him.
    until("the way out", 5_000, fn -> match?({:flee, _}, :sys.get_state(life()).routine) end)
    until("a place to avoid", fn -> match?([{^at, _}], :sys.get_state(life()).memory.deadly) end)

    # The service falls while he goes to bed, and what it wrote down stays.
    Agent.update(hour, fn _ -> 5 end)
    old = life()
    Process.exit(old, :kill)
    until("a new life", fn -> life() != old and :sys.get_state(life()).id end)
    assert [{^at, until}] = :sys.get_state(life()).memory.deadly
    assert (until - Agents.Clock.wall()) in (5 * 3_600_000)..(6 * 3_600_000)
  end

  test "whoever is in the world already does not wait for his turn to come" do
    # The second of the cast, whose turn comes after four seconds.
    luma = FakeWorld.body("Luma Rasante", 8, "Paladin")
    %{world: world} = field(players: 2, friar: luma)
    began = System.monotonic_time(:millisecond)
    id = luma["id"]
    until("her first order", 15_000, fn -> Enum.any?(FakeWorld.did(world, "provide"), &(&1["args"]["id"] == id)) end)
    assert System.monotonic_time(:millisecond) - began < 3_500
  end

  test "makes room for the new things first" do
    %{world: world} = field(friar: %{FakeWorld.body(@zeca, 41, "Knight") | "bag" => %{6526 => 100}})
    until("the new things", 15_000, fn -> FakeWorld.did(world, "provide") != [] end)

    orders =
      for %{"op" => op, "args" => args} <- FakeWorld.orders(world),
          op in ["move", "provide"],
          do: {op, args["item"]["id"]}

    assert [{"move", 6526}, {"provide", nil}] = Enum.take(orders, 2)
  end

  test "goes to the temple when nothing is left to hunt with, and elsewhere after two blocks" do
    nothing = %{"gold" => 0, "hp" => 60, "mana" => 0, "bag" => %{284 => 100}, "town" => "Thais"}
    zeca = Map.merge(FakeWorld.body(@zeca, 41, "Knight"), nothing)
    merchant = %{"id" => 800, "kind" => "npc", "name" => "Xodet", "x" => 96, "y" => 100, "z" => 7}
    # The world gives nothing.
    %{world: world} = field(friar: zeca, answers: %{"provide" => fn _ -> true end})
    FakeWorld.change(world, &%{&1 | creatures: [merchant | &1.creatures]})
    until("the rest", 15_000, fn -> :sys.get_state(life()).rest_until > Agents.Clock.now() + 200_000 end)
    assert match?({:flee, _}, :sys.get_state(life()).routine) or :sys.get_state(life()).routine == nil

    # There he sells his empty flasks.
    until("the sale", 20_000, fn -> FakeWorld.did(world, "sell") != [] end)

    # Healed and with money, he hunts, and is blocked at the same place twice.
    FakeWorld.change(world, @zeca, &%{&1 | "gold" => 1_000, "hp" => &1["maxHp"], "bag" => %{266 => 5}})

    for deadly <- [0, 1] do
      :sys.replace_state(life(), &%{&1 | rest_until: Agents.Clock.now()})
      until("a hunt", 15_000, fn -> match?({:hunt, _}, :sys.get_state(life()).routine) end)
      {:hunt, hunt} = :sys.get_state(life()).routine
      FakeWorld.change(world, @zeca, &%{&1 | "pos" => %{"x" => 100, "y" => 100, "z" => 7}})
      until("the place", fn -> Agents.Body.state(@zeca)["pos"]["x"] in 99..101 end)
      Process.exit(hunt, :blocked)
      until("the news", fn -> :sys.get_state(life()).routine == nil end)
      assert length(:sys.get_state(life()).memory.deadly) == deadly
    end
  end

  test "gets arrows when there are none and no way to a shop, for all the money there is" do
    archer = %{"bank" => 328, "worn" => %{"hand" => "bow"}, "bag" => %{266 => 5}}
    %{world: world} = field(friar: Map.merge(FakeWorld.body(@zeca, 53, "Paladin"), archer))
    asked = fn -> length(FakeWorld.did(world, "provide")) end
    until("the things of the arrival", 15_000, fn -> asked.() == 1 end)
    # Surrounded: every hunt fails at once.
    FakeWorld.change(world, &%{&1 | stuck: true})
    until("a hunt that failed", 30_000, fn -> :sys.get_state(life()).failures > 0 end)
    # Not again right after the last time.
    again = fn since -> :sys.replace_state(life(), &%{&1 | rest_until: Agents.Clock.now(), provided_at: since}) end
    failures = :sys.get_state(life()).failures
    again.(Agents.Clock.now())
    until("the next one", 30_000, fn -> :sys.get_state(life()).failures > failures end)
    assert asked.() == 1
    again.(Agents.Clock.now() - 21 * 60_000)
    until("new things", 30_000, fn -> asked.() == 2 end)
  end

  test "gets arrows when surrounded by what it cannot shoot, after a flight that got nowhere" do
    archer = %{"bank" => 328, "worn" => %{"hand" => "bow"}, "bag" => %{266 => 5}}
    %{world: world} = field(friar: Map.merge(FakeWorld.body(@zeca, 53, "Paladin"), archer))
    asked = fn -> length(FakeWorld.did(world, "provide")) end
    until("the things of the arrival", 15_000, fn -> asked.() == 1 end)
    :sys.replace_state(life(), &%{&1 | provided_at: Agents.Clock.now() - 21 * 60_000})
    beside = &Map.put(FakeWorld.rat(900, {0, 0}), "beside", &1)
    FakeWorld.change(world, &%{&1 | stuck: true, creatures: [beside.(@zeca)]})
    until("a flight", 30_000, fn -> match?({:flee, _}, :sys.get_state(life()).routine) end)
    assert asked.() == 1

    # Each would try for a while.
    until("new things", 30_000, fn ->
      with {:flee, flight} <- :sys.get_state(life()).routine, do: Process.exit(flight, :blocked)
      asked.() == 2
    end)
  end

  test "goes to the temple to sleep when a monster is beside him" do
    {:ok, hour} = Agent.start_link(fn -> 12 end)
    %{world: world} = field(hour: fn -> Agent.get(hour, & &1) end)
    hunting(world)
    FakeWorld.change(world, @zeca, &Map.put(&1, "town", "Thais"))
    Agent.update(hour, fn _ -> 5 end)
    # The hunt is over, and the rats are still there.
    :sys.replace_state(life(), fn %{routine: {:hunt, hunt}} = state ->
      Process.exit(hunt, :shutdown)
      state
    end)

    until("the way home", 10_000, fn -> match?({:flee, _}, :sys.get_state(life()).routine) end)
    # In the temple nobody fights.
    until("the temple", 30_000, fn -> elem(Agents.Spot.at(FakeWorld.body(world, @zeca)["pos"]), 0) <= 102 end)
    FakeWorld.change(world, @zeca, &Map.put(&1, "pz", true))
    until("the end of his day", 10_000, fn -> not here?(world) end)
  end

  test "ends the hunt at bedtime, and does not try to leave during a fight" do
    {:ok, hour} = Agent.start_link(fn -> 12 end)
    %{world: world} = field(hour: fn -> Agent.get(hour, & &1) end)
    hunting(world)
    FakeWorld.change(world, @zeca, &Map.merge(&1, %{"town" => "Thais", "conditions" => ["in_fight"]}))
    # Between two monsters: none in sight, and the last blow was just now.
    FakeWorld.change(world, &%{&1 | creatures: []})
    until("nobody in sight", fn -> Agents.Acts.foe(Agents.Body.state(@zeca), 20) == nil end)
    Agent.update(hour, fn _ -> 5 end)
    until("the way home", 10_000, fn -> match?({:flee, _}, :sys.get_state(life()).routine) end)
    assert here?(world)
    until("the temple", 30_000, fn -> elem(Agents.Spot.at(FakeWorld.body(world, @zeca)["pos"]), 0) <= 102 end)
    FakeWorld.change(world, @zeca, &Map.put(&1, "pz", true))
    until("the end of his day", 10_000, fn -> not here?(world) end)
  end

  test "gets a backpack for the bag of the first day" do
    %{world: world} = field()
    until("the arrival", fn -> here?(world) end)
    FakeWorld.change(world, @zeca, &Map.merge(&1, %{"pack" => "Bag", "slots" => 8}))
    until("a kill", 20_000, fn -> exp(world) > 1_000 end)

    :sys.replace_state(life(), fn state ->
      with {:hunt, hunt} <- state.routine, do: Process.exit(hunt, :shutdown)
      state
    end)

    until("the backpack", 30_000, fn -> FakeWorld.body(world, @zeca)["pack"] == "Backpack" end)
    # Once is enough.
    packs = for %{"args" => %{"bag" => []}} <- FakeWorld.did(world, "provide"), do: 1
    assert length(packs) == 1
  end

  test "whoever stands on one tile for too long says why and hunts again" do
    Logger.configure(level: :warning)
    on_exit(fn -> Logger.configure(level: :error) end)
    %{world: world} = field()
    hunting(world)

    log =
      capture_log(fn ->
        # Something keeps him, and nobody knows what.
        %{routine: {:hunt, hunt}} = :sys.get_state(life())
        :erlang.suspend_process(hunt)

        until("another hunt", 20_000, fn ->
          :sys.replace_state(life(), fn state ->
            {here, _} = Process.get(:stands)
            Process.put(:stands, {here, Agents.Clock.now() - 11 * 60_000})
            state
          end)

          match?({:hunt, other} when other != hunt, :sys.get_state(life()).routine)
        end)

        kills = exp(world)
        until("another kill", 20_000, fn -> exp(world) > kills end)
      end)

    assert log =~ ~r/Zeca Trovao stood on one tile for 10 minutes, doing hunt for \d+ s, in .*Agents\./
  end

  test "whoever sleeps, or does not play, stays away and goes home" do
    luma = FakeWorld.body("Luma Rasante", 8, "Paladin")
    {:ok, hour} = Agent.start_link(fn -> 5 end)
    %{world: world} = field(hour: fn -> Agent.get(hour, & &1) end, friar: luma)
    until("her way home", 10_000, fn -> FakeWorld.did(world, "despawn") != [] end)
    Process.sleep(2_500)
    assert FakeWorld.did(world, "spawn") == []
    Agent.update(hour, fn _ -> 9 end)
    until("his day", fn -> here?(world) end)
    assert FakeWorld.body(world, "Luma Rasante") == nil
  end
end
