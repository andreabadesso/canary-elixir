defmodule Agents.Hunting.PartyTest do
  @moduledoc "Whole parties in the fake world: hired, led, spoken to, resumed and sent home."
  use ExUnit.Case
  import Eventually
  alias Agents.{Body, Guide}
  alias Agents.Hunting.Parties

  @moduletag :capture_log
  @leader "Someone"
  @here {105, 105}

  setup_all do: FakeAtlas.share()

  setup context do
    answers = %{
      "bridge" => fn _ -> %{commands: []} end,
      "ask" => fn %{"system" => system} ->
        # The strategist stays silent.
        if system =~ "combinados",
          do: %{
            answer: %{
              reply: "Fechado, puxo 3 por vez.",
              by: "knight",
              duties: [%{who: ["knight"], pull: 3}, %{who: ["druid"], guard: "leader"}]
            }
          },
          else: 404
      end
    }

    gateway = FakeGateway.start(answers)
    start_supervised!({FakeAccounts, %{}})
    start_supervised!({Finch, name: Agents.Http})
    start_supervised!({Registry, keys: :unique, name: Agents.Names})
    start_supervised!({Task.Supervisor, name: Agents.Tasks})
    start_supervised!({Guide, []})
    start_supervised!({Agents.Link, key: "k", gateway: gateway.url, names: Parties.names()})
    start_supervised!({Agents.Audience, key: "k", gateway: gateway.url, names: [], count: 0})
    start_supervised!(Agents.Bodies)
    file = Path.join(System.tmp_dir!(), "parties-#{System.unique_integer([:positive])}.json")
    on_exit(fn -> File.rm(file) end)
    options = [key: "k", gateway: gateway.url, accounts: FakeAccounts, file: file]
    world = start_supervised!({FakeWorld, creatures: [person(context[:at] || @here)]})
    begin(options)
    %{world: world, gateway: gateway, kept: file, options: options}
  end

  defp begin(options) do
    start_supervised!({DynamicSupervisor, name: Agents.Hunting.Bands, strategy: :one_for_one})
    start_supervised!({Parties, options})
  end

  defp person(at),
    do:
      Map.merge(FakeWorld.person(@leader, at), %{
        "level" => 50,
        "vocation" => "Master Sorcerer",
        "party" => true,
        "hp" => 100
      })

  defp leader(world, change) do
    FakeWorld.change(world, fn state ->
      %{state | creatures: Enum.map(state.creatures, &if(&1["id"] == 900, do: change.(&1), else: &1))}
    end)
  end

  defp appear(world, monster), do: FakeWorld.change(world, &%{&1 | creatures: &1.creatures ++ [monster]})

  defp clear(world),
    do: FakeWorld.change(world, &%{&1 | creatures: Enum.filter(&1.creatures, fn one -> one["id"] == 900 end)})

  defp wish(world, wish, level \\ 50, members \\ []) do
    {x, y} = @here

    FakeWorld.call(world, %{
      "op" => "party",
      "wish" => wish,
      "id" => 900,
      "name" => @leader,
      "level" => level,
      "vocation" => "Master Sorcerer",
      "pos" => %{"x" => x, "y" => y, "z" => 7},
      "members" => members
    })
  end

  defp report, do: List.first(Parties.report())
  defp members, do: (report() || %{members: []}).members

  defp full(world),
    do: until("three companions", fn -> length(members()) == 3 and FakeWorld.heard?(world, "Party completa") end)

  defp named(role), do: Enum.find(members(), &(&1.role == role)).name
  defp id(world, role), do: FakeWorld.body(world, named(role))["id"]
  defp x(world, name), do: FakeWorld.body(world, name)["pos"]["x"]
  defp did(world, op, id), do: for(%{"player" => ^id} = order <- FakeWorld.did(world, op), do: order["args"])

  defp dressed(world, id),
    do: Enum.count(FakeWorld.did(world, "muster"), &(&1["args"]["gear"] != nil and &1["args"]["id"] == id))

  test "one call completes the party, which protects its leader and goes home when told", %{
    world: world,
    gateway: gateway
  } do
    wish(world, "")
    full(world)
    assert members() |> Enum.map(& &1.role) |> Enum.sort() == [:druid, :knight, :paladin]
    mustered = for %{"args" => %{"gear" => _} = args} <- FakeWorld.did(world, "muster"), do: args
    assert length(mustered) == 3
    assert Enum.all?(mustered, &(&1["leader"] == 900))
    knight = named(:knight)
    [druid_id, knight_id] = [id(world, :druid), id(world, :knight)]

    leader(world, &%{&1 | "hp" => 45})

    until("the druid healing the leader", fn ->
      %{"text" => ~s(exura sio "Someone")} in FakeWorld.said(world, druid_id)
    end)

    leader(world, &%{&1 | "hp" => 100})

    {x, y} = @here

    appear(
      world,
      Map.put(%{FakeWorld.rat(9000, {x + 4, y}) | "name" => "Dragon"} |> Map.put("tough", true), "prey", 900)
    )

    until("an attack on the dragon", fn ->
      Enum.any?(FakeWorld.did(world, "attack"), &(&1["args"]["creature"] == 9000))
    end)

    until("the knight calling it over", fn ->
      Enum.any?(FakeWorld.said(world, knight_id), &(&1["text"] == "exeta res"))
    end)

    # Nobody orders the person around.
    assert Enum.all?(FakeWorld.orders(world), &(&1["player"] != 900))
    clear(world)

    # Left far behind: comes walking by the map.
    FakeWorld.change(world, knight, &%{&1 | "pos" => %{"x" => x + 20, "y" => y, "z" => 7}, "path" => []})
    [{_, party, _, _}] = DynamicSupervisor.which_children(Agents.Hunting.Bands)
    until("the knight on the way", fn -> :sys.get_state(party).walks != %{} end)
    # New code: the way goes on in another process.
    %{walks: %{^knight => {old, ref, _}}} = :sys.get_state(party)
    assert %{walks: %{^knight => {new, ^ref, _}}} = :sys.replace_state(party, &Agents.Hunting.Party.renew/1)
    assert new != old and not Process.alive?(old)
    until("the knight back", fn -> x(world, knight) <= x + 6 end)

    leader(world, &%{&1 | "x" => x + 8})
    until("the companions following", fn -> Enum.all?(members(), &(abs(x(world, &1.name) - x - 8) <= 6)) end)

    FakeWorld.says(world, @leader, "knight, vai na frente")

    until("the knight agreeing to lead", fn ->
      Enum.count(FakeWorld.said(world), &(&1["text"] =~ "Vou na frente")) == 1
    end)

    asked = fn -> Enum.count(FakeGateway.heard(gateway, "ask"), &(&1["system"] =~ "combinados")) end
    assert asked.() == 0
    FakeWorld.says(world, @leader, "knight puxa uns 3 de cada vez e druid cura eu primeiro")
    until("the answer to a longer arrangement", fn -> FakeWorld.heard?(world, "Fechado") end)
    # Three heard it, the model was asked once.
    assert asked.() == 1
    assert report().agreement == "knight: post=front pull=3; druid: guard=leader"

    FakeWorld.says(world, @leader, "esperem ai")
    until("the companions waiting", fn -> report().holding end)
    FakeWorld.says(world, @leader, "tchau")
    until("the party ending", fn -> Parties.report() == [] end)
    until("everybody leaving", fn -> length(FakeWorld.did(world, "despawn")) == 3 end)
    until("their bodies ending", fn -> Registry.lookup(Agents.Names, knight) == [] end)
  end

  test "a companion who dies is back, dressed again, and heals itself meanwhile", %{world: world} do
    wish(world, "")
    full(world)
    [knight, knight_id] = [named(:knight), id(world, :knight)]
    before = dressed(world, knight_id)
    FakeWorld.die(world, knight)
    until("the knight away", fn -> Body.state(knight) == nil end)

    until("the knight back and dressed", 12_000, fn ->
      Body.state(knight) != nil and dressed(world, knight_id) > before
    end)

    assert report().deaths == 1
  end

  test "a new life of the service brings back the parties and what they had arranged", %{
    world: world,
    options: options,
    kept: file
  } do
    wish(world, "")
    full(world)
    FakeWorld.says(world, @leader, "knight na frente")
    until("the agreement, on the disk", fn -> File.read!(file) =~ ~s("post":"front") end)
    stop_supervised!(Parties)
    stop_supervised!(Agents.Hunting.Bands)
    assert %{"parties" => [%{"name" => @leader}]} = file |> File.read!() |> JSON.decode!()
    begin(options)
    until("the party coming back", 15_000, fn -> length(members()) == 3 end)
    assert report().agreement == "knight: post=front"
    wish(world, "sair")
    until("everybody leaving", fn -> Parties.report() == [] end)

    until("the disk", fn ->
      match?(
        %{"parties" => [], "agreements" => %{"someone" => %{"knight" => %{"post" => "front"}}}},
        file |> File.read!() |> JSON.decode!()
      )
    end)
  end

  test "a party that falls is begun again", %{world: world} do
    wish(world, "")
    full(world)
    pid = Parties.party(@leader)
    Process.exit(pid, :kill)
    until("another party", 15_000, fn -> Parties.party(@leader) not in [nil, pid] and length(members()) == 3 end)
  end

  test "a leader far above their companions gets them back at the new level", %{world: world} do
    wish(world, "")
    full(world)
    leader(world, &%{&1 | "level" => 90})
    until("the news of the level", fn -> report().level == 90 end)
    others = for one <- members(), do: %{"name" => one.name, "vocation" => "Knight"}
    wish(world, "", 90, others)
    until("companions of level 90", 15_000, fn -> Enum.map(members(), & &1.level) == [90, 90, 90] end)
  end

  # The leader's own character, played here.
  defp possess(world, change \\ & &1) do
    {x, y} = @here
    pos = %{"x" => x, "y" => y, "z" => 7}
    body = FakeWorld.body(@leader, 50, "Master Sorcerer")

    more = %{
      "id" => 900,
      "pos" => pos,
      "town" => "Thais",
      "magic" => 60,
      "bag" => %{266 => 1},
      "hp" => 400,
      "maxHp" => 400,
      "mana" => 1500,
      "maxMana" => 1500
    }

    body = change.(Map.merge(body, more))
    FakeWorld.change(world, &%{&1 | creatures: [], bodies: Map.put(&1.bodies, @leader, body)})
  end

  test "on autopilot the leader hunts, is supplied, and is handed back when they speak up", %{world: world} do
    wish(world, "")
    full(world)
    possess(world)
    wish(world, "caçar 60")
    until("the news", fn -> FakeWorld.heard?(world, "Piloto automático ligado até o level 60: Rat") end)
    until("the leader walking", fn -> did(world, "walk", 900) != [] end)

    until("potions", 12_000, fn ->
      Enum.any?(FakeWorld.did(world, "give"), &(&1["args"]["player"] == @leader and &1["args"]["item"] == 237))
    end)

    assert Enum.all?(FakeWorld.did(world, "give"), &(&1["args"]["count"] <= 60))
    %{"x" => x, "y" => y} = FakeWorld.body(world, @leader)["pos"]
    appear(world, Map.put(FakeWorld.rat(9001, {x + 3, y}), "prey", 900))
    until("the leader attacking", fn -> did(world, "attack", 900) != [] or did(world, "say", 900) != [] end)
    assert %{untilLevel: 60} = report().autopilot
    # However the person fought until then, companions too.
    modes = FakeWorld.did(world, "modes")
    assert Enum.all?(modes, &(&1["args"] == %{"fight" => 1, "chase" => false, "secure" => true}))
    assert 900 in Enum.map(modes, & &1["player"]) and length(modes) == 4
    stops = length(did(world, "stop", 900))
    FakeWorld.says(world, @leader, "esperem")
    until("the character handed back", fn -> report().autopilot == nil end)
    until("standing", fn -> length(did(world, "stop", 900)) > stops or FakeWorld.body(world, @leader)["path"] == [] end)
    wish(world, "caçar 55")
    until("the order from the chat", fn -> match?(%{untilLevel: 55}, report().autopilot) end)
    wish(world, "parar")
    until("the control given back", fn -> report().autopilot == nil end)
    until("the news of it", fn -> FakeWorld.heard?(world, "o controle é seu") end)
    assert length(members()) == 3
  end

  test "a leader with nothing at all is supplied as well", %{world: world} do
    wish(world, "")
    full(world)
    possess(world)
    FakeWorld.change(world, @leader, &%{&1 | "bag" => %{}, "worn" => %{}})
    wish(world, "caçar 60")
    until("potions", 12_000, fn -> Enum.any?(FakeWorld.did(world, "give"), &(&1["args"]["player"] == @leader)) end)
  end

  test "a hunt ends at its level, at the temple, companions included", %{world: world} do
    wish(world, "")
    full(world)
    possess(world)
    wish(world, "caçar 51")
    until("the hunt", fn -> match?(%{autopilot: %{}}, report()) end)
    known = length(FakeWorld.orders(world))
    FakeWorld.change(world, @leader, &%{&1 | "level" => 51})
    later = fn op -> world |> FakeWorld.orders() |> Enum.drop(known) |> Enum.filter(&(&1["op"] == op)) end

    until("the way home", fn ->
      match?([%{"args" => %{"player" => @leader, "x" => 100, "y" => 100}}], later.("teleport"))
    end)

    until("the companions coming along", fn -> length(later.("muster")) >= 3 end)
    assert report().autopilot == nil
  end

  test "comes at once when the leader went through a teleport", %{world: world} do
    wish(world, "")
    full(world)
    names = Enum.map(members(), & &1.name)
    known = length(FakeWorld.orders(world))
    # Out of sight: the party tells where.
    leader(world, &Map.merge(&1, %{"x" => 130, "y" => 128}))
    there = %{"id" => 900, "x" => 130, "y" => 128, "z" => 7}
    for name <- names, do: FakeWorld.change(world, name, &Map.put(&1, "lead", there))

    called = fn ->
      for %{"op" => "muster", "args" => args} <- Enum.drop(FakeWorld.orders(world), known), do: args["id"]
    end

    # Whoever looks for the way on foot takes seven seconds to give up.
    until("all three", 3_000, fn -> length(Enum.uniq(called.())) == 3 end)
  end

  test "goes home when the leader is gone, though a companion leads the party then", %{world: world} do
    wish(world, "")
    full(world)
    names = Enum.map(members(), & &1.name)
    FakeWorld.change(world, &%{&1 | creatures: Enum.reject(&1.creatures, fn one -> one["id"] == 900 end)})
    other = %{"id" => id(world, :knight), "x" => 100, "y" => 100, "z" => 7}
    for name <- names, do: FakeWorld.change(world, name, &Map.put(&1, "lead", other))
    told? = &(Body.state(&1)["lead"] != nil and Agents.Senses.creature(Body.state(&1), 900) == nil)
    until("the news", fn -> Enum.all?(names, told?) end)
    [{_, party, _, _}] = DynamicSupervisor.which_children(Agents.Hunting.Bands)
    :sys.replace_state(party, &update_in(&1.company.leader_seen_at, fn at -> at - 91_000 end))
    until("nobody left", 15_000, fn -> Enum.all?(names, &(FakeWorld.body(world, &1) == nil)) end)
  end

  test "a party dismissed on the way to its hunt leaves the leader standing", %{world: world} do
    wish(world, "")
    full(world)
    possess(world, &put_in(&1["pos"]["x"], 95))

    assert {:ok, %{"Rat" => 3}} =
             Parties.drive(@leader, {140, 104, 7}, 60, 30)
             |> then(&if(match?({:ok, _}, &1), do: &1, else: flunk(inspect(&1))))

    until("the leader on the way", fn -> FakeWorld.body(world, @leader)["path"] != [] end)
    assert Parties.dismiss(@leader)
    until("the order to stop", fn -> did(world, "stop", 900) != [] end)
    Process.sleep(200)
    at = FakeWorld.body(world, @leader)["pos"]
    Process.sleep(300)
    assert FakeWorld.body(world, @leader)["pos"] == at
  end

  test "news is acted on at once, even right after another look", %{world: world} do
    wish(world, "")
    full(world)
    party = Parties.party(@leader)
    %{company: company} = :sys.get_state(party)

    for _ <- 1..10 do
      # As if the clock had just asked.
      %{looked_at: before} = :sys.replace_state(party, &%{&1 | looked_at: &1.looked_at + 1_000})
      for %{name: name, me: me} <- company.members, do: send(party, {:body, name, me})
      send(party, {:round, 0, Enum.map(company.members, & &1.name)})
      assert :sys.get_state(party).looked_at != before
      Process.sleep(20)
    end
  end

  test "a leader hurt on the long way to the hunt heals by reflex", %{world: world} do
    wish(world, "")
    full(world)
    possess(world, &%{put_in(&1["pos"]["x"], 95) | "hp" => 120})
    # Behind the wall with the hole, so far that the hunt's own ground does not reach.
    {:ok, _} = Parties.drive(@leader, {148, 104, 7}, 60, 30)
    until("a healing spell", fn -> Enum.any?(did(world, "say", 900), &(&1["text"] =~ "exura")) end)
  end

  test "whoever is alone, or already served, is told so", %{world: world} do
    wish(world, "tchau")
    until("nobody to dismiss", fn -> FakeWorld.heard?(world, "Você não tem companheiros para dispensar.") end)
    assert Parties.drive(@leader, nil, 60) == {:error, :no_party}
    wish(world, "")
    full(world)
    wish(world, "")
    until("nothing to do", fn -> FakeWorld.heard?(world, "Sua party já está completa.") end)
    wish(world, "parar")
    until("no autopilot", fn -> FakeWorld.heard?(world, "O piloto automático já estava desligado.") end)
  end

  test "companions found in the world with nobody to follow go home", %{world: world} do
    FakeWorld.change(world, fn state ->
      put_in(state.bodies["Tito Muralha"], FakeWorld.body("Tito Muralha", 50, "Knight"))
    end)

    until("the way home", 9_000, fn -> FakeWorld.body(world, "Tito Muralha") == nil end)
  end
end
