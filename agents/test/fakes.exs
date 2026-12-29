defmodule FakeGateway do
  @moduledoc "Answers /bridge, /ask and the others with whatever the test says."
  @behaviour Plug
  import Plug.Conn

  def start(answers) do
    {:ok, agent} = Agent.start_link(fn -> %{answers: answers, heard: []} end)
    {:ok, server} = Bandit.start_link(plug: {__MODULE__, agent}, ip: {127, 0, 0, 1}, port: 0, startup_log: false)
    {:ok, {_, port}} = ThousandIsland.listener_info(server)
    %{agent: agent, server: server, url: "http://127.0.0.1:#{port}", port: port}
  end

  def answer(gateway, name, fun), do: Agent.update(gateway.agent, &put_in(&1.answers[name], fun))

  @doc "The packets it read, or what else it was asked, oldest first."
  def heard(gateway, name \\ "bridge"),
    do: for({^name, body} <- Agent.get(gateway.agent, &Enum.reverse(&1.heard)), do: body)

  @impl true
  def init(agent), do: agent

  @impl true
  def call(conn, agent) do
    [name] = conn.path_info
    {:ok, body, conn} = read_body(conn)
    body = JSON.decode!(body)
    Agent.update(agent, &%{&1 | heard: [{name, body} | &1.heard]})
    answer = Agent.get(agent, & &1.answers[name]) || fn _ -> 404 end

    case answer.(body) do
      status when is_integer(status) -> send_resp(conn, status, "no")
      text when is_binary(text) -> send_resp(conn, 200, text)
      reply -> send_resp(conn, 200, JSON.encode!(reply))
    end
  end
end

defmodule FakeAtlas do
  @moduledoc """
  The ground under the fake world: a field in Thais with rats, a wall with a hole in it,
  and a shop. One floor up, a wall with a gap at {106, 96, 6}, and a grate the map knows
  and the game does not, from {105, 92, 6} to the other side. Another one like it, at
  {112, 92, 6}, is all that leads to {116, 92, 6}.
  """

  @wide 60
  @high 40

  @doc """
  Shares the field with everybody. The first tile is {90, 90, 0}, the ground is floor 7.
  `more` adds `links`, `{kind, at, to}`, `people`, `{name, role, place}`, and `spawns`,
  `{monster, place}`.
  """
  def share(more \\ []) do
    people = Keyword.get(more, :people, [])
    link = fn {kind, from, to} -> {[{"kind", kind}, {"at", at(from)}, {"to", at(to)}]} end
    ground = for y <- 90..129, x <- 90..149, into: <<>>, do: <<if(x == 130 and y != 128, do: 0, else: 1)>>
    inside? = &(&1 in 100..117 and &2 in 92..96 and &1 != 114 and (&1 != 106 or &2 == 96))
    loft = for y <- 90..129, x <- 90..149, into: <<>>, do: <<if(inside?.(x, y), do: 1, else: 0)>>
    cells = :binary.copy(<<0>>, @wide * @high * 6) <> loft <> ground

    world =
      {[
         {"x0", 90},
         {"y0", 90},
         {"width", @wide},
         {"height", @high},
         {"floors", 8},
         {"links",
          Enum.map(
            [
              {"grate", {105, 92, 6}, {107, 92, 6}},
              {"grate", {112, 92, 6}, {116, 92, 6}} | Keyword.get(more, :links, [])
            ],
            link
          )},
         {"doors", {[]}},
         {"towns", [{[{"id", 8}, {"name", "Thais"}, {"temple", at({100, 100, 7})}]}]},
         {"npcs",
          for(
            {name, _, at} <- [{"Xodet", nil, {96, 100, 7}}, {"Galuna", nil, {112, 120, 7}} | people],
            do: {[{"name", name}, {"at", at(at)}]}
          )},
         {"spawns",
          for(
            {name, at} <-
              [{"Rat", {118, 100, 7}}, {"Rat", {118, 108, 7}}, {"Rat", {112, 104, 7}} | Keyword.get(more, :spawns, [])],
            do: {[{"name", name}, {"at", at(at)}]}
          )}
       ]}

    atlas = Atlas.Baker.bake(world, cells, cells, facts(people))
    # Without the colours, as the service loads it.
    Atlas.share(%{atlas | grid: %{atlas.grid | colors: nil, color_blocks: nil}})
  end

  defp at({x, y, z}), do: {[{"x", x}, {"y", y}, {"z", z}]}

  defp facts(people) do
    spell = fn words, level, mana ->
      {[{"name", words}, {"words", words}, {"level", level}, {"mana", mana}, {"vocations", ["Druid"]}]}
    end

    monster = fn name, exp, hostile, elements, worst ->
      {[
         {"name", name},
         {"exp", exp},
         {"hp", 20},
         {"speed", 100},
         {"maxHit", worst},
         {"hostile", hostile},
         {"elements", {elements}},
         {"loot", []}
       ]}
    end

    shop =
      for {id, side, price} <- [
            {266, "buy", 50},
            {3577, "buy", 5},
            {3447, "buy", 3},
            {3351, "buy", 580},
            {3353, "buy", 120},
            {3264, "sell", 25},
            {284, "sell", 5}
          ],
          do: {[{"id", id}, {"name", "x"}, {side, price}]}

    people = for {name, role, _} <- people, do: {name, {[{"role", role}, {"shop", []}, {"keywords", []}]}}

    %{
      items:
        {[
           {"266", "health potion"},
           {"3351", "steel helmet"},
           {"3353", "soldier helmet"},
           {"236", "strong health potion"},
           {"268", "mana potion"},
           {"3577", "meat"},
           {"3447", "arrow"},
           {"3264", "sword"},
           {"6526", "christmas token"},
           {"283", "empty potion flask"},
           {"284", "empty potion flask"}
         ]},
      knowledge:
        {[
           {"npcs", {[{"Xodet", {[{"role", "normal"}, {"shop", shop}, {"keywords", []}]}} | people]}},
           {"foods", [3577]},
           {"spells",
            [
              spell.("utevo lux", 8, 20),
              spell.("exura", 8, 20),
              spell.("exura gran", 20, 70),
              spell.("exura infir ico", 1, 10),
              spell.("exori flam", 14, 20),
              spell.("exori tera", 13, 20)
            ] ++
              [
                spell.("exura ico", 8, 40),
                spell.("exori ico", 16, 30),
                spell.("exura vita", 30, 160),
                spell.("exori", 35, 115)
              ]}
         ]},
      bestiary: [
        monster.("Rat", 15, true, [], 8),
        monster.("Wasp", 24, true, [{"earth", 100}, {"fire", -10}], 8),
        monster.("Dragon", 700, true, [], 8),
        monster.("Deer", 0, false, [], 8),
        # Little to win, and it hits hard.
        monster.("Brute", 20, true, [], 100)
      ]
    }
  end
end

defmodule FakeWorld do
  @moduledoc """
  The field of `FakeAtlas`: characters who walk, fight and trade as they are told, rats
  that die of it, wasps that only a spell hurts, and people who talk.
  """
  use GenServer

  def start_link(options), do: GenServer.start_link(__MODULE__, options)
  def call(world, call), do: GenServer.cast(world, {:call, call})
  @doc "What the world answers to an order from now on: `answer.(args)`, `{:error, reason}` to refuse it."
  def answers(world, op, answer), do: change(world, &put_in(&1.answers[op], answer))
  def refuse(world, reasons), do: GenServer.cast(world, {:refuse, reasons})
  def orders(world), do: GenServer.call(world, :orders)
  def did(world, op), do: for(%{"op" => ^op} = order <- orders(world), do: order)

  @doc "What was said, by anybody or by one character: the arguments."
  def said(world, id \\ nil),
    do: for(%{"player" => who} = order <- did(world, "say"), id in [nil, who], do: order["args"])

  def heard?(world, words),
    do: Enum.any?(orders(world), &(&1["op"] in ["say", "tell"] and &1["args"]["text"] =~ words))

  def body(world, name), do: GenServer.call(world, {:body, name})

  @doc "Changes a character, `change.(body)`, or anything else, `change.(state)`."
  def change(world, name, change), do: GenServer.call(world, {:change, name, change})
  def change(world, change), do: GenServer.call(world, {:change, change})

  @doc "An event for a character, as the world tells it."
  def happens(world, name, event), do: GenServer.cast(world, {:event, name, event})

  @doc "Somebody with a client of their own says something to whoever hears it."
  def says(world, person, text),
    do:
      GenServer.cast(
        world,
        {:said,
         %{
           "kind" => "say",
           "author" => person,
           "authorKind" => "player",
           "authorId" => 900,
           "type" => 1,
           "text" => text
         }}
      )

  def person(name, {x, y}),
    do: %{
      "id" => 900,
      "kind" => "player",
      "name" => name,
      "level" => 40,
      "vocation" => "Knight",
      "x" => x,
      "y" => y,
      "z" => 7
    }

  def brute(id, at), do: %{rat(id, at) | "name" => "Brute"}

  def rat(id, {x, y}),
    do: %{"id" => id, "kind" => "monster", "name" => "Rat", "x" => x, "y" => y, "z" => 7, "hp" => 100}

  def wasp(id, at), do: Map.put(%{rat(id, at) | "name" => "Wasp"}, "tough", true)

  def die(world, name), do: GenServer.cast(world, {:die, name})
  @doc "The world is stopped and started: nobody is in it."
  def restart(world), do: change(world, &%{&1 | bodies: %{}, hello: true, results: []})

  def friar(name), do: %{body(name, 20, "Elder Druid") | "id" => 77}

  def body(name, level, vocation) do
    %{
      "id" => 1_000 + :erlang.phash2(name),
      "name" => name,
      "pos" => %{"x" => 100, "y" => 100, "z" => 7},
      "hp" => 245,
      "maxHp" => 245,
      "mana" => 450,
      "maxMana" => 450,
      "level" => level,
      "vocation" => vocation,
      "exp" => 1_000,
      "gold" => 500,
      "bank" => 0,
      "cap" => 400,
      "conditions" => [],
      "walking" => false,
      "path" => [],
      "rest" => 0,
      "bag" => %{},
      # What it wears by slot, as names, and how many arrows are in the quiver.
      "worn" => %{},
      "quiver" => 0
    }
  end

  @impl true
  def init(options) do
    send(self(), :tick)
    friar = options[:friar]

    {:ok,
     %{
       bodies: if(friar, do: %{friar["name"] => friar}, else: %{}),
       creatures: Keyword.get(options, :creatures, []),
       online: Keyword.get(options, :online, true),
       hello: true,
       orders: [],
       results: [],
       events: [],
       gone: [],
       calls: [],
       refusals: [],
       answers: Keyword.get(options, :answers, %{}),
       # Nobody can walk.
       stuck: false
     }}
  end

  @impl true
  def handle_call(:orders, _, state), do: {:reply, Enum.reverse(state.orders), state}
  def handle_call({:body, name}, _, state), do: {:reply, state.bodies[name], state}
  def handle_call({:change, change}, _, state), do: {:reply, :ok, change.(state)}
  def handle_call({:change, name, change}, _, state), do: {:reply, :ok, update_in(state.bodies[name], change)}

  @impl true
  def handle_cast({:call, call}, state), do: {:noreply, %{state | calls: state.calls ++ [call]}}
  def handle_cast({:refuse, reasons}, state), do: {:noreply, %{state | refusals: reasons}}
  def handle_cast({:event, name, event}, state), do: {:noreply, tell(state, name, event)}

  def handle_cast({:said, event}, state),
    do: {:noreply, state.bodies |> Map.keys() |> Enum.reduce(state, &tell(&2, &1, event))}

  def handle_cast({:die, name}, state) do
    state = tell(state, name, %{"kind" => "death"})
    {:noreply, %{state | gone: [state.bodies[name]["id"]], bodies: Map.delete(state.bodies, name)}}
  end

  @impl true
  def handle_info(:tick, state) do
    Process.send_after(self(), :tick, 10)
    state = state.bodies |> Map.values() |> Enum.reduce(state, &(&1 |> live(state.creatures) |> fight(&2)))

    packet = %{
      "key" => "k",
      "events" => state.events,
      "results" => state.results,
      "gone" => state.gone,
      "calls" => state.calls,
      "states" => for({_, body} <- state.bodies, do: sense(body, state))
    }

    packet = if state.hello, do: Map.put(packet, "hello", true), else: packet

    case deliver(packet) do
      # The same is said again with the next one.
      :nobody ->
        {:noreply, state}

      commands ->
        {:noreply,
         Enum.reduce(commands, %{state | results: [], events: [], gone: [], calls: [], hello: false}, &obey/2)}
    end
  end

  # The world goes on while the service starts again, and so does this one.
  defp deliver(packet) do
    packet |> Agents.Link.receive_packet(5_000) |> JSON.encode!() |> JSON.decode!()
  catch
    :exit, _ -> :nobody
  end

  defp tell(state, name, event) do
    with %{"id" => id} <- state.bodies[name],
         do: %{state | events: state.events ++ [Map.merge(event, %{"player" => id, "name" => name})]},
         else: (_ -> state)
  end

  defp sense(%{"pos" => pos} = body, state) do
    others =
      for {_, %{"pos" => at} = other} <- state.bodies, other["id"] != body["id"] do
        Map.merge(at, %{
          "id" => other["id"],
          "kind" => "player",
          "name" => other["name"],
          "level" => 8,
          "vocation" => "Knight"
        })
      end

    creatures =
      for one <- state.creatures, do: if(one["beside"], do: Map.merge(one, %{pos | "x" => pos["x"] + 1}), else: one)

    near = Enum.filter(creatures ++ others, &(max(abs(&1["x"] - pos["x"]), abs(&1["y"] - pos["y"])) <= 7))
    body |> Map.put("creatures", near) |> Map.drop(["path", "bag", "rest", "worn", "quiver"])
  end

  defp live(%{"follow" => _, "pos" => %{"x" => x}} = body, _) when x > 101, do: put_in(body["pos"]["x"], x - 1)

  # A step takes a few ticks.
  defp live(%{"path" => [_ | _], "rest" => rest} = body, _) when rest > 0, do: %{body | "rest" => rest - 1}

  # Nobody walks through anybody.
  defp live(%{"path" => [direction | path]} = body, creatures) do
    {dx, dy} = Atlas.Route.move(direction)
    pos = Map.merge(body["pos"], %{"x" => body["pos"]["x"] + dx, "y" => body["pos"]["y"] + dy})

    if Enum.any?(creatures, &(Map.take(&1, ["x", "y", "z"]) == pos)),
      do: %{body | "path" => [], "walking" => false},
      else: %{body | "pos" => pos, "path" => path, "walking" => path != [], "rest" => 2}
  end

  defp live(body, _), do: body

  # Goes after what it attacks, which loses a fiftieth of its health at a time.
  defp fight(%{"target" => id, "pos" => pos} = body, state) do
    case Enum.find(state.creatures, &(&1["id"] == id)) do
      nil ->
        put_in(state.bodies[body["name"]], Map.delete(body, "target"))

      %{"x" => x, "y" => y} when abs(x - :erlang.map_get("x", pos)) > 1 or abs(y - :erlang.map_get("y", pos)) > 1 ->
        toward = fn from, to -> from + min(1, max(-1, to - from)) end
        pos = %{pos | "x" => toward.(pos["x"], x), "y" => toward.(pos["y"], y)}
        put_in(state.bodies[body["name"]], %{body | "pos" => pos})

      %{"tough" => true, "hp" => hp} when hp > 0 ->
        put_in(state.bodies[body["name"]], body)

      %{"hp" => hp} = foe when hp > 2 ->
        creatures = [%{foe | "hp" => hp - 2} | List.delete(state.creatures, foe)]
        put_in(%{state | creatures: creatures}.bodies[body["name"]], body)

      foe ->
        body = body |> Map.delete("target") |> Map.update!("exp", &(&1 + 15))
        state = put_in(%{state | creatures: List.delete(state.creatures, foe)}.bodies[body["name"]], body)
        tell(state, body["name"], %{"kind" => "text", "type" => 31, "text" => "Loot of a rat: nothing."})
    end
  end

  defp fight(body, state), do: put_in(state.bodies[body["name"]], body)

  defp obey(command, state) do
    who = Enum.find_value(state.bodies, fn {name, body} -> body["id"] == command["player"] && name end)

    {result, state} =
      case state.answers[command["op"]] do
        nil -> act(command["op"], command["args"], who, state)
        answer -> {answer.(command["args"]), state}
      end

    result =
      case result do
        {:error, reason} -> %{"ok" => false, "error" => reason}
        data -> %{"ok" => true, "data" => data}
      end

    %{state | orders: [command | state.orders], results: state.results ++ [Map.put(result, "id", command["id"])]}
  end

  # Whoever is there already is taken over as it stands.
  defp act("spawn", %{"name" => name}, _, state) when is_map_key(state.bodies, name), do: {true, state}

  defp act("spawn", %{"name" => "Frei Serafim" = name}, _, state), do: {true, put_in(state.bodies[name], friar(name))}

  defp act("spawn", %{"name" => name, "companion" => true}, _, state) do
    {vocation, build, {x, y, z}} = FakeAccounts.build(name)
    place = %{"pos" => %{"x" => x, "y" => y, "z" => z}, "town" => "Thais", "magic" => build.magic}
    made = %{"hp" => build.hp, "maxHp" => build.hp, "mana" => build.mana, "maxMana" => build.mana}
    body = name |> body(build.level, to_string(vocation)) |> Map.merge(place) |> Map.merge(made)
    {true, put_in(state.bodies[name], body)}
  end

  defp act("spawn", %{"name" => name}, _, state), do: {true, put_in(state.bodies[name], body(name, 8, "Knight"))}

  defp act("online", _, _, state) do
    people = for %{"kind" => "player"} = one <- state.creatures, do: Map.take(one, ["id", "name"])
    {people ++ for({name, body} <- state.bodies, do: %{"id" => body["id"], "name" => name}), state}
  end

  defp act("teleport", %{"player" => name} = to, _, state),
    do: {true, put_in(state.bodies[name]["pos"], Map.take(to, ["x", "y", "z"]))}

  defp act(op, %{"id" => id} = args, _, state) when op in ["muster", "supply"] do
    case Enum.find(state.bodies, fn {_, body} -> body["id"] == id end) do
      nil ->
        {{:error, "that companion is not in the world"}, state}

      {name, body} ->
        body = if op == "muster", do: beside(body, whoever(state, args["leader"]), args["near"] || 3), else: body

        body =
          Map.update!(
            body,
            "bag",
            &Map.merge(&1, Map.new(args["bag"] || [], fn item -> {item["id"], item["count"]} end))
          )

        {true, put_in(state.bodies[name], body)}
    end
  end

  # A bigger bag, and what else does not matter to anybody.
  defp act("provide", %{"id" => id, "bag" => [], "gear" => %{"backpack" => _}}, _, state) do
    {name, _} = Enum.find(state.bodies, fn {_, body} -> body["id"] == id end)
    {true, update_in(state.bodies[name], &Map.merge(&1, %{"slots" => 20, "pack" => "Backpack"}))}
  end

  defp act("provide", %{"id" => id, "bag" => bag}, _, state) do
    {name, _} = Enum.find(state.bodies, fn {_, body} -> body["id"] == id end)
    # The arrows are for a quiver, which only an archer has.
    things = for %{"id" => id, "count" => count} = item <- bag, !item["quiver"], into: %{}, do: {id, count}
    %{"bag" => has} = body = state.bodies[name]
    free = (body["slots"] || 20) - Enum.count(has, fn {_, count} -> count > 0 end)
    {known, new} = Enum.split_with(things, fn {id, _} -> Map.get(has, id, 0) > 0 end)
    things = Map.new(known ++ Enum.take(new, max(free, 0)))
    {true, update_in(state.bodies[name]["bag"], &Map.merge(&1, things, fn _, has, new -> max(has, new) end))}
  end

  defp act("where", %{"id" => id}, _, state) do
    case whoever(state, id) do
      nil -> {%{"online" => state.online, "x" => 100, "y" => 100, "z" => 7}, state}
      one -> {one |> Map.merge(place(one)) |> Map.take(["x", "y", "z", "level"]) |> Map.put("online", true), state}
    end
  end

  defp act("where", _, _, state), do: {%{"online" => state.online, "x" => 100, "y" => 100, "z" => 7}, state}
  defp act("bless", _, _, %{refusals: [reason | rest]} = state), do: {{:error, reason}, %{state | refusals: rest}}
  defp act("bless", args, _, state), do: {%{"given" => 7, "price" => args["agreed"]}, state}
  defp act("approach", _, _, state), do: {true, put_in(state.bodies["Frei Serafim"]["pos"]["x"], 105)}
  defp act("tell", _, _, state), do: {true, state}
  defp act(_, _, nil, state), do: {{:error, "nobody"}, state}

  defp act("despawn", _, who, state) do
    {true, %{state | gone: [state.bodies[who]["id"]], bodies: Map.delete(state.bodies, who)}}
  end

  defp act("follow", %{"creature" => id}, who, state), do: {true, put_in(state.bodies[who]["follow"], id)}

  defp act("stop", _, who, state),
    do: {true, update_in(state.bodies[who], &(&1 |> Map.drop(["follow", "target"]) |> Map.put("path", [])))}

  defp act("spells", _, _, state), do: {[%{"words" => "utevo lux"}], state}

  defp act("walk", _, _, %{stuck: true} = state), do: {{:error, "stuck"}, state}
  defp act("walk", _, _, %{stuck: why} = state) when is_binary(why), do: {{:error, why}, state}
  defp act("walk", %{"dirs" => []}, _, state), do: {{:error, "invalid path"}, state}

  defp act("walk", %{"dirs" => path}, who, state),
    do: {true, update_in(state.bodies[who], &%{&1 | "path" => path, "walking" => path != []})}

  defp act("attack", %{"creature" => id}, who, state), do: {true, put_in(state.bodies[who]["target"], id)}

  defp act("inventory", _, who, state) do
    names = %{
      266 => "health potion",
      268 => "mana potion",
      236 => "strong health potion",
      3577 => "meat",
      3264 => "sword",
      3457 => "shovel",
      3447 => "arrow",
      3066 => "Snakebite Rod",
      3282 => "Morning Star",
      3277 => "spear",
      3350 => "bow"
    }

    names = Map.merge(Atlas.shared().lore.items, names)
    %{"bag" => bag, "worn" => worn, "quiver" => loaded} = state.bodies[who]

    items =
      for {id, count} <- bag, count > 0, do: %{"id" => id, "name" => names[id] || "thing", "count" => count}

    worn = for {slot, name} <- worn, into: %{}, do: {slot, %{"id" => 2, "name" => name, "count" => 1}}
    arrows = if loaded > 0, do: [%{"id" => 3447, "name" => "arrow", "count" => loaded}], else: []
    worn = if worn["right_hand"], do: put_in(worn["right_hand"]["items"], arrows), else: worn
    slots = state.bodies[who]["slots"] || 20
    pack = state.bodies[who]["pack"] || "Backpack"
    pack = %{"id" => 1, "name" => pack, "count" => 1, "capacity" => slots, "items" => items}
    # An empty table comes as a list.
    equipment = if worn == %{} and items == [], do: [], else: Map.put(worn, "backpack", pack)
    {%{"equipment" => equipment}, state}
  end

  defp act("move", %{"item" => %{"id" => 3447}, "to" => %{"slot" => "right_hand"}, "count" => count}, who, state) do
    load = &%{&1 | "quiver" => &1["quiver"] + count, "bag" => Map.update!(&1["bag"], 3447, fn has -> has - count end)}
    {true, update_in(state.bodies[who], load)}
  end

  # A full stack of gold becomes a platinum coin, but only used on somebody.
  defp act("useOn", %{"item" => %{"id" => 3031}, "target" => %{"self" => true}}, who, state) do
    change = fn %{3031 => gold} = bag when gold >= 100 -> bag |> Map.put(3031, gold - 100) |> Map.put(3035, 1) end
    {true, update_in(state.bodies[who]["bag"], change)}
  end

  # What was in the hand lands in the bag.
  defp act("move", %{"item" => %{"id" => id}, "to" => %{"slot" => "left_hand" = slot}}, who, state)
       when id in [3066, 3282, 3277, 3350] do
    names = %{3066 => "Snakebite Rod", 3282 => "Morning Star", 3277 => "Spear", 3350 => "Bow"}
    %{"worn" => worn, "bag" => bag} = state.bodies[who]
    old = for {one, name} <- names, name == worn[slot], into: %{}, do: {one, 1}
    bag = bag |> Map.update!(id, &(&1 - 1)) |> Map.merge(old)
    {true, update_in(state.bodies[who], &%{&1 | "worn" => Map.put(worn, slot, names[id]), "bag" => bag})}
  end

  # Nobody buys the thing with this number, and it is heavy.
  defp act("move", %{"item" => %{"id" => 999}, "to" => %{"x" => _}, "count" => count}, who, state) do
    drop = &%{&1 | "bag" => Map.update!(&1["bag"], 999, fn has -> has - count end), "cap" => &1["cap"] + 60 * count}
    {true, update_in(state.bodies[who], drop)}
  end

  # Tokens, flasks, meat and spears can be thrown down.
  defp act("move", %{"item" => %{"id" => id}, "to" => %{"x" => _}, "count" => count}, who, state)
       when id in [6526, 283, 284, 285, 3282, 3577, 3277],
       do: {true, update_in(state.bodies[who]["bag"][id], &(&1 - min(count, 100)))}

  defp act("say", %{"mode" => "npc", "text" => "trade"}, who, state) do
    offers = %{
      "266:0" => "50|0|health potion",
      "3577:0" => "5|0|meat",
      "3447:0" => "3|0|arrow",
      "3264:0" => "0|25|sword"
    }

    # Both kinds, for whoever has any.
    flasks = %{"283:0" => "0|5|empty potion flask", "284:0" => "0|5|empty potion flask"}
    offers = if state.bodies[who]["bag"][284], do: Map.merge(offers, flasks), else: offers

    {true, tell(state, who, %{"kind" => "shop", "author" => "Xodet", "text" => "", "extra" => offers})}
  end

  defp act("say", %{"mode" => "npc"}, who, state) do
    {true,
     tell(state, who, %{
       "kind" => "say",
       "author" => "Xodet",
       "authorKind" => "npc",
       "authorId" => 800,
       "type" => 1,
       "text" => "Hello."
     })}
  end

  defp act("say", %{"mode" => "private"}, _, state), do: {true, state}

  defp act("say", %{"text" => "exori flam"}, who, state) do
    burn = &if(&1["id"] == state.bodies[who]["target"], do: %{&1 | "hp" => max(0, &1["hp"] - 50)}, else: &1)
    {true, %{state | creatures: Enum.map(state.creatures, burn)}}
  end

  # Whoever speaks aloud hears it, too.
  defp act("say", %{"text" => text}, who, state) do
    {true,
     tell(state, who, %{
       "kind" => "say",
       "author" => who,
       "authorKind" => "player",
       "authorId" => state.bodies[who]["id"],
       "type" => 1,
       "text" => text
     })}
  end

  defp act("buy", %{"id" => id, "count" => count}, who, state), do: {true, carry(state, who, id, count, -count * 50)}
  defp act("sell", %{"id" => id, "count" => count}, who, state), do: {true, carry(state, who, id, -count, count * 25)}
  defp act(_, _, _, state), do: {true, state}

  defp whoever(state, id),
    do: Enum.find(state.creatures, &(&1["id"] == id)) || Enum.find(Map.values(state.bodies), &(&1["id"] == id))

  defp place(%{"pos" => pos}), do: pos
  defp place(one), do: Map.take(one, ["x", "y", "z"])

  defp beside(body, leader, near) do
    %{"x" => x, "y" => y, "z" => z} = to = place(leader)
    pos = body["pos"]
    far = pos["z"] != z or max(abs(pos["x"] - x), abs(pos["y"] - y)) > near
    if far, do: %{body | "pos" => %{to | "x" => x + 1}, "path" => []}, else: body
  end

  defp carry(state, who, id, count, gold) do
    update_in(state.bodies[who], fn body ->
      %{body | "gold" => body["gold"] + gold, "bag" => Map.update(body["bag"], id, count, &(&1 + count))}
    end)
  end
end

defmodule FakeAccounts do
  @moduledoc "Characters without a database. What the players remember stays from one life of the service to the next."
  use Agent

  def start_link(notes), do: Agent.start_link(fn -> notes end, name: __MODULE__)
  def character(_, _), do: 1
  def tailor(1, _), do: :ok
  def player(%{name: name}, "sintetico-" <> _), do: name
  def player(%{name: name}, "companhia-" <> _), do: name

  # Whoever is made to measure, for the world to know what comes in.
  def tailor(name, vocation, build, at),
    do: Agent.update(__MODULE__, &Map.put(&1, {:build, name}, {vocation, build, at}))

  def build(name), do: Agent.get(__MODULE__, & &1[{:build, name}])
  def memory(name), do: Agent.get(__MODULE__, & &1[name])
  def remember(name, text), do: Agent.update(__MODULE__, &Map.put(&1, name, text))
end

defmodule Eventually do
  def until(what, ms \\ 8_000, done), do: wait(what, System.monotonic_time(:millisecond) + ms, done)

  defp wait(what, limit, done) do
    cond do
      done.() -> :ok
      System.monotonic_time(:millisecond) > limit -> raise "never happened: #{what}"
      true -> Process.sleep(10) && wait(what, limit, done)
    end
  end
end
