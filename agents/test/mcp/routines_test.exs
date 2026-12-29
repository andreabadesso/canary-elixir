defmodule Agents.Mcp.RoutinesTest do
  @moduledoc "With the real sandbox: `ROUTINES_RUNNER` says how to start it."
  use Agents.McpCase
  alias Agents.Mcp.{Routines, Sandbox}

  @moduletag :sandbox
  @rats [FakeWorld.rat(7, {112, 100}), FakeWorld.rat(8, {118, 107})]

  setup_all do
    path = Path.join(System.tmp_dir!(), "routines-#{System.unique_integer([:positive])}")
    on_exit(fn -> kill_sandbox() end)
    sandbox(path)
    {:ok, sandbox_at: path}
  end

  # It stays when the test that started it ends: with its output elsewhere the port is closed, so it tells its number first.
  defp sandbox(path) do
    File.rm(path)
    runner = to_charlist(System.fetch_env!("ROUTINES_RUNNER"))
    env = [{~c"ROUTINES_SOCKET", to_charlist(path)}, {~c"RUNNER", runner}]
    args = ["-c", "echo $$; exec $RUNNER >/dev/null 2>&1 </dev/null"]
    port = Port.open({:spawn_executable, System.find_executable("sh")}, [:binary, args: args, env: env])
    pid = receive(do: ({^port, {:data, number}} -> String.trim(number)))
    :persistent_term.put(__MODULE__, pid)
    until("the sandbox", fn -> File.exists?(path) end)
  end

  defp kill_sandbox, do: System.cmd("sh", ["-c", "kill -9 #{:persistent_term.get(__MODULE__)} 2>/dev/null; true"])
  defp here(_), do: until("the sandbox is known", fn -> Sandbox.templates() != [] end)

  defp save(source, options \\ []) do
    given = %{name: "mine", description: "of mine", source: source, autostart: false}
    use_tool("save_routine", Map.merge(given, Map.new(options)))
  end

  defp run(source, params \\ %{}) do
    save(source)
    use_tool("start_routine", %{name: "mine", params: params})
  end

  defp ended(name \\ "mine") do
    until("the end of #{name}", 30_000, fn -> Routines.running("Bia") |> Enum.all?(&(&1.name != name)) end)
    use_tool("routine_log", %{routine: name, lines: 200})
  end

  defp texts(type), do: for(%{"text" => text} <- use_tool("recent_events", %{types: [type], limit: 200}), do: text)

  describe "a routine of the agent" do
    setup [:here, :enter]

    test "is kept, read, listed and deleted" do
      assert use_tool("routine_guide") =~ "bot.patrol_to({x,y,z,monsters})"
      assert save("return 1") == %{"saved" => "mine"}

      assert save("const = 1", name: "wrong") ==
               {:error, "not saved, it does not compile: SyntaxError: variable name expected"}

      assert %{"templates" => templates, "yours" => yours, "runs" => []} = use_tool("list_routines")
      assert ["follow", "hunt", "resupply", "sentinel"] = templates |> Enum.map(& &1["name"]) |> Enum.sort()
      assert Enum.all?(templates, &(&1["description"] =~ "params:"))
      assert yours == [%{"name" => "mine", "description" => "of mine", "autostart" => false}]
      assert use_tool("read_routine", %{name: "mine"}) == "return 1"
      assert use_tool("read_routine", %{name: "hunt"}) =~ "async function restock"
      assert use_tool("read_routine", %{name: "none"}) == {:error, ~s(no routine is called "none")}
      assert use_tool("delete_routine", %{name: "mine"}) == %{"deleted" => true}
      assert use_tool("delete_routine", %{name: "mine"}) == %{"deleted" => false}

      assert {:error, ~s(you have no routine called "mine"; list_routines shows what exists)} =
               use_tool("start_routine", %{name: "mine"})
    end

    test "sees the character, uses the tools of the agent and answers", %{world: world} do
      FakeWorld.change(world, "Bia", &%{&1 | "bag" => %{266 => 3}})
      until("the bags are seen", fn -> Enum.any?(Agents.Body.look_in_bags("Bia")["carried"], &(&1.id == 266)) end)

      # A passage that let it through no more is nothing a routine is told of.
      for _ <- 1..3, do: Agents.Body.stumbled("Bia", {140, 100, 7})

      report =
        run(
          """
          const { you } = await bot.look_around({ map: false });
          const before = bot.state;
          bot.log("I am", you.name, before.pos);
          await bot.walk_to({ x: 103, y: 100, z: 7 });
          return { from: before.pos.x, to: bot.state.pos.x, potions: bot.count("Health Potion"), keys: Object.keys(before).sort(), given: params };
          """,
          %{b: 1, a: %{c: nil}}
        )

      assert %{"id" => id, "name" => "mine", "params" => %{"b" => 1}, "lastLog" => [_ | _]} = report
      assert %{"status" => "finished", "result" => result, "log" => [line], "runningSeconds" => _} = ended()
      assert line =~ ~r/\A\d\d:\d\d:\d\d I am Bia {"x":100,"y":100,"z":7}\z/

      assert %{"from" => 100, "to" => 103, "potions" => 3, "given" => %{"b" => 1, "a" => %{"c" => nil}}, "keys" => keys} =
               result

      assert ["bank", "cap", "conditions", "creatures", "deaths", "exp", "gold", "hp"] = Enum.take(keys, 8)
      assert "items" in keys and "where" in keys
      refute Enum.any?(["carried", "worn", "quiver", "searched", "trade", "reflexes", "closed"], &(&1 in keys))
      assert ["Routine mine finished: {" <> _] = texts("routine_ended")
      assert %{"id" => ^id} = use_tool("routine_log", %{routine: to_string(id)})
      assert use_tool("routine_log", %{routine: "none"}) == {:error, "no such run"}
    end

    @tag creatures: @rats
    test "is told who fights back and what stands near" do
      run("""
      return bot.enemies.map(({ id, distance, exp, hostile }) => [id, distance, exp > 0, hostile]);
      """)

      assert %{"result" => []} = ended()

      run("""
      await bot.walk_to({ x: 109, y: 100, z: 7 });
      const near = bot.enemies.map(({ id, distance, exp, hostile }) => [id, distance, exp > 0, hostile]);
      return [near, await bot.patrol_points({ x: 114, y: 104, z: 7, radius: 12 }), await bot.patrol_to({ x: 118, y: 100, z: 7 }), await bot.patrol_to({ x: 104, y: 100, z: 7, monsters: ["dragon"] })];
      """)

      assert %{"result" => [[[7, 3, true, true]], places, %{"arrived" => false, "spotted" => 7}, %{"arrived" => true}]} =
               ended()

      assert %{"x" => 112, "y" => 104, "z" => 7} in places
      assert length(places) == 3
    end

    test "gets refusals as errors, for what it does wrong, too" do
      run("""
      const wrong = [];
      for (const [name, args] of [["follow", { creature: 1 }], ["walk_to", { nonsense: 1 }], ["say", {}], ["patrol_to", { x: 1 }]])
        await bot[name](args).catch((error) => wrong.push(error.message));
      bot.log(...wrong.map((one) => one + ";"));
      await bot.follow({ creature: "Ana" });
      """)

      assert %{"status" => "failed", "error" => ~S|Error: you do not see "Ana" here (line 5)|, "log" => [line]} =
               ended()

      assert line =~
               ~s(you do not see "1" here; walk_to: arguments Unrecognized key: "nonsense"; say: text Invalid input: expected string, received undefined;)

      assert line =~ "patrol_to: y Invalid input: expected number, received undefined; z Invalid input"
      assert [~S|Routine mine failed: Error: you do not see "Ana" here (line 5)|] = texts("routine_ended")
    end

    test "hears what happens and wakes the agent", %{world: world} do
      assert %{"status" => "running"} =
               run("""
               bot.on("heard", async (event) => { await bot.say({ text: "Hey " + event.from + "!" }); bot.notify(event.fromKind + " said " + event.data.text); });
               const { type } = await bot.waitFor((event) => event.type === "private_message", 20);
               return type;
               """)

      wait = meanwhile("wait_for_events", %{seconds: 20, types: ["routine_says"]})
      Process.sleep(200)
      FakeWorld.says(world, "Ana", "oi, tudo bem?")
      assert %{"events" => events, "routines" => [%{"name" => "mine"} | _]} = Task.await(wait, 25_000)

      assert %{"text" => "mine: player said oi, tudo bem?", "data" => %{"routine" => _}} =
               Enum.find(events, &(&1["type"] == "routine_says"))

      assert FakeWorld.heard?(world, "Hey Ana!")
      FakeWorld.happens(world, "Bia", %{"kind" => "private", "author" => "Ana", "type" => 4, "text" => "psst"})
      assert %{"result" => "private_message"} = ended()
    end

    test "has the character for itself while it walks, until it is stopped", %{world: world} do
      assert %{"status" => "running", "id" => id} =
               run(
                 "for (;;) { await bot.walk_to({ x: 125, y: 100, z: 7 }); await bot.walk_to({ x: 100, y: 100, z: 7 }); }"
               )

      assert {:error, taken} = use_tool("walk_to", %{x: 102, y: 102, z: 7})
      assert taken == "routine mine##{id} is walking the character right now: stop that routine first"

      assert %{"stopped" => [%{"status" => "stopped", "lastLog" => ["stopped by the agent"]}]} =
               use_tool("stop_routine")

      place = at(world)
      Process.sleep(500)
      assert at(world) == place
      assert use_tool("stop_routine") == %{"stopped" => []}
      assert %{"arrived" => true} = use_tool("walk_to", %{x: 102, y: 102, z: 7})
      # The agent knows that already.
      assert %{"events" => []} = use_tool("wait_for_events", %{seconds: 1})
      assert ["Routine mine stopped"] = texts("routine_ended")
    end

    test "is one of four at most, and only once" do
      for n <- 1..5, do: save("await bot.sleep(60)", name: "r#{n}")
      for n <- 1..4, do: assert(%{"status" => "running"} = use_tool("start_routine", %{name: "r#{n}"}))
      assert use_tool("start_routine", %{name: "r5"}) == {:error, "at most 4 routines run at once: stop one first"}
      assert %{"stopped" => [%{"name" => "r2"}]} = use_tool("stop_routine", %{routine: "r2"})
      assert use_tool("start_routine", %{name: "r1"}) == {:error, ~s("r1" is already running: stop it first)}
      assert [%{"routines" => ["r1", "r3", "r4"]}] = use_tool("list_characters")
      assert %{"routines" => [%{"name" => "r1", "status" => "running"}, _, _]} = use_tool("enter_world")
      assert use_tool("leave_world") == %{"left" => "Bia"}
      assert Routines.running("Bia") == []
    end

    test "that hogs the processor is cut off, and the others go on" do
      save("for (let i = 0; ; i++) { await bot.sleep(0.05); bot.log(i); }", name: "good")
      use_tool("start_routine", %{name: "good"})
      assert %{"status" => "failed", "error" => error} = run("for (;;) {}")
      assert error =~ "kept the processor busy for more than 300 ms"
      run("const all = []; for (;;) all.push(new Array(100000).fill(1));")
      assert %{"status" => "failed"} = ended()
      before = length(use_tool("routine_log", %{routine: "good", lines: 200})["log"])
      Process.sleep(500)
      assert length(use_tool("routine_log", %{routine: "good", lines: 200})["log"]) > before
    end
  end

  describe "the autopilot" do
    setup [:here, :enter]

    @tag parties: []
    test "takes over from the routines" do
      save("for (;;) await bot.sleep(1);")
      use_tool("complete_party")
      use_tool("start_routine", %{name: "mine"})
      assert {:error, _} = use_tool("party_hunt", %{action: "start", at: %{x: 92, y: 126, z: 7}, radius: 6})
      assert %{"around" => _} = use_tool("party_hunt", %{action: "start", at: %{x: 118, y: 104, z: 7}})
      assert Routines.running("Bia") == []
      assert ["Routine mine stopped"] = texts("routine_ended")
      use_tool("party_hunt", %{action: "stop"})
    end
  end

  describe "a template" do
    setup [:here, :enter]

    @tag creatures: @rats
    test "hunt walks from spawn to spawn and kills what it finds", %{world: world} do
      params = %{at: %{x: 114, y: 104, z: 7}, radius: 12, restock: false, minutes: 0.4}
      assert %{"status" => "running"} = use_tool("start_routine", %{name: "hunt", params: params})
      until("both are dead", 24_000, fn -> :sys.get_state(world).creatures == [] end)

      assert %{"status" => "finished", "result" => %{"reason" => "time is up", "kills" => 2}, "log" => log} =
               ended("hunt")

      assert Enum.any?(log, &(&1 =~ "patrolling 3 spots"))
      assert Enum.any?(texts("routine_says"), &(&1 =~ "hunt: hunt over: time is up. 2 kills"))
    end

    @tag creatures: [npc(800, "Xodet", {103, 100})]
    test "resupply sells, buys, banks and comes back", %{world: world} do
      FakeWorld.change(world, "Bia", &%{&1 | "bag" => %{3264 => 2}})
      Agents.Body.look_in_bags("Bia")

      params = %{
        sell: [%{npc: "Xodet", items: ["sword"]}],
        buy: %{npc: "Xodet", items: %{"health potion" => 4}},
        bank: false
      }

      use_tool("start_routine", %{name: "resupply", params: params})
      assert %{"status" => "finished", "result" => [_, _]} = ended("resupply")
      assert %{266 => 4, 3264 => 0} = FakeWorld.body(world, "Bia")["bag"]
      assert at(world) |> Agents.Spot.distance({100, 100, 7}) <= 1
    end

    @tag creatures: [FakeWorld.person("Ana", {110, 100})]
    test "follow stays next to a friend, and sentinel tells of a stranger", %{world: world} do
      use_tool("walk_to", %{x: 105, y: 100, z: 7})
      use_tool("start_routine", %{name: "follow", params: %{player: "ana"}})
      until("next to her", fn -> Agents.Spot.distance(at(world), {110, 100, 7}) <= 2 end)
      use_tool("start_routine", %{name: "sentinel", params: %{any_player: true, reply: "Oi!"}})
      until("it is told", fn -> Enum.any?(texts("routine_says"), &(&1 =~ "sentinel: Ana is")) end)
      FakeWorld.says(world, "Ana", "hello")
      until("it answers", fn -> FakeWorld.heard?(world, "Oi!") end)
    end
  end

  describe "with autostart" do
    setup [:here, :enter]
    @describetag :capture_log

    @source ~S|bot.log("here at", bot.state.pos.x); for (;;) await bot.sleep(1);|

    test "a routine begins whenever the character comes in, dead or not", %{world: world} do
      save(@source, autostart: true)
      assert Routines.running("Bia") == []
      use_tool("leave_world")
      use_tool("enter_world")
      until("it runs", fn -> match?([%{name: "mine"}], Routines.running("Bia")) end)
      [%{id: id}] = Routines.running("Bia")
      FakeWorld.die(world, "Bia")
      until("another runs", 15_000, fn -> match?([%{id: other}] when other != id, Routines.running("Bia")) end)
      runs = use_tool("list_routines")["runs"]
      assert [%{"id" => ^id, "status" => "stopped", "lastLog" => log}, %{"status" => "running"}] = runs
      assert "the character left the world" in log
    end

    test "a routine is back after the sandbox was away, and one without it is not", %{sandbox_at: path} do
      save(@source, autostart: true)
      save("await bot.sleep(600)", name: "other")
      for name <- ["mine", "other"], do: use_tool("start_routine", %{name: name})
      kill_sandbox()
      until("both are over", fn -> Routines.running("Bia") == [] end)
      assert {:error, "routines are not available at the moment"} = use_tool("start_routine", %{name: "other"})
      assert "Routine other failed: the sandbox was restarted" in texts("routine_ended")
      sandbox(path)
      until("it is back", fn -> match?([%{name: "mine"}], Routines.running("Bia")) end)
    end
  end

  describe "without the sandbox" do
    setup :enter
    @tag sandbox_at: "/nonexistent/socket"
    test "the agent hears why nothing runs, and still reads what is its own" do
      assert %{"templates" => [], "yours" => [], "runs" => []} = use_tool("list_routines")
      assert {:error, "routines are not available at the moment"} = save("return 1")
      assert use_tool("stop_routine") == %{"stopped" => []}
      assert %{"arrived" => true} = use_tool("walk_to", %{x: 102, y: 100, z: 7})
    end
  end
end
