defmodule Agents.Mcp.SoulTest do
  use Agents.McpCase
  alias Agents.{Body, Link}
  alias Agents.Mcp.{Soul, Souls}

  defp types(name \\ "Bia"), do: Soul.read(name, &Enum.map(&1.events, fn event -> event.type end))
  defp claimed?(name), do: String.downcase(name) in :sys.get_state(Link).names

  describe "in the world" do
    setup :enter

    test "comes back after a death, and the agent hears of it", %{world: world} do
      FakeWorld.die(world, "Bia")
      until("dead", fn -> Body.state("Bia") == nil end)
      # A tool waits for the return instead of refusing.
      assert %{"meanwhile" => [%{"type" => "died"}, %{"type" => "respawned"}]} = use_tool("stop")
      assert ["respawned", "died" | _] = types()
      refute "left_world" in types()
      assert %{"session" => %{"deaths" => 1}} = use_tool("character_sheet")
    end

    test "comes back after a restart of the world", %{world: world} do
      FakeWorld.restart(world)
      until("back", fn -> "respawned" in types() end)
      assert "left_world" in types()
    end

    test "stays away once it left, and stays when it may not leave", %{world: world} do
      FakeWorld.answers(world, "despawn", fn _ -> {:error, "you are in combat"} end)
      assert use_tool("leave_world") == {:error, "you are in combat"}
      assert Soul.wanted?("Bia")
      FakeWorld.change(world, &%{&1 | answers: Map.delete(&1.answers, "despawn")})
      assert use_tool("leave_world") == %{"left" => "Bia"}
      refute Soul.wanted?("Bia")
      Process.sleep(4_500)
      assert FakeWorld.body(world, "Bia") == nil
      assert {:error, "Bia is not in the world: call enter_world"} = use_tool("stop")
    end

    test "walks for the last one who asks", %{world: world} do
      first = meanwhile("walk_to", %{x: 125, y: 100, z: 7})
      until("on its way", fn -> elem(at(world), 0) > 101 end)
      second = meanwhile("walk_to", %{x: 100, y: 100, z: 7})
      assert {:error, "the walk was interrupted by another order"} = Task.await(first, 20_000)
      assert %{"arrived" => true, "position" => %{"x" => 100}} = Task.await(second, 20_000)
    end

    test "a walk ends with stop", %{world: world} do
      walk = meanwhile("walk_to", %{x: 125, y: 100, z: 7})
      until("on its way", fn -> elem(at(world), 0) > 101 end)
      assert %{"stopped" => true} = use_tool("stop")
      assert {:error, "the walk was interrupted by another order"} = Task.await(walk, 20_000)
    end

    test "a word of the owner interrupts a walk", %{world: world} do
      walk = meanwhile("walk_to", %{x: 125, y: 100, z: 7})
      until("on its way", fn -> elem(at(world), 0) > 101 end)
      FakeWorld.happens(world, "Bia", %{"kind" => "owner", "text" => "come home"})
      answer = Task.await(walk, 20_000)

      assert %{"interrupted" => "owner_message: Your owner says: come home", "position" => %{"y" => 100}, "where" => _} =
               answer

      assert [%{"type" => "owner_message", "data" => %{"text" => "come home"}}] = answer["meanwhile"]
      # Told once.
      refute use_tool("stop")["meanwhile"]
    end

    test "chatter does not interrupt a walk", %{world: world} do
      walk = meanwhile("walk_to", %{x: 106, y: 100, z: 7})
      FakeWorld.says(world, "Ana", "oi")

      assert %{"arrived" => true, "meanwhile" => [%{"type" => "heard", "text" => "Ana says: oi"} = heard]} =
               Task.await(walk, 20_000)

      refute heard["data"]
    end

    @tag creatures: [
           %{"id" => 7, "kind" => "monster", "name" => "Rat", "x" => 101, "y" => 100, "z" => 7, "hp" => 1_000_000}
         ]
    test "a client that hangs up ends what it asked for, and misses no news", %{world: world, port: port} do
      hang_up(port, "attack", %{timeout: 120}, fn -> FakeWorld.did(world, "attack") != [] end)
      until("nobody attacks", 12_000, fn -> :sys.get_state(soul("Bia")).watching == %{} end)

      hang_up(port, "wait_for_events", %{seconds: 60}, fn -> :sys.get_state(soul("Bia")).waiting != [] end)
      Process.sleep(200)
      FakeWorld.happens(world, "Bia", %{"kind" => "owner", "text" => "hey"})
      Process.sleep(1_000)
      assert %{"events" => [%{"type" => "owner_message"}]} = use_tool("wait_for_events", %{seconds: 10})
    end

    test "is not anybody else's to play", _ do
      assert {:error, "that character belongs to somebody else"} =
               use_tool("stop", %{}, token: "token-of-ana", query: "?character=Bia")

      assert {:error, "choose one of your characters: " <> _} =
               use_tool("enter_world", %{character: "Bia"}, token: "token-of-ana")
    end

    test "goes on with a body that others had already, or that fell", %{world: world} do
      ana = [token: "token-of-ana"]
      :ok = Agents.Bodies.ensure("Ana Clara")
      assert %{"you" => _} = use_tool("enter_world", %{character: "Ana Clara"}, ana)
      [{body, _}] = Registry.lookup(Agents.Names, "Bia")
      Soul.note("Bia", "message", "before")
      before = soul("Bia")
      Process.exit(body, :kill)
      until("another soul", fn -> soul("Bia") not in [nil, before] end)
      until("another body", fn -> Soul.read("Bia", & &1.body) != nil end)
      # The diary fell with it.
      refute "message" in types()
      FakeWorld.happens(world, "Bia", %{"kind" => "owner", "text" => "hey"})
      assert %{"events" => [%{"type" => "owner_message"}]} = use_tool("wait_for_events", %{seconds: 10})
      assert length(Registry.lookup(Agents.Names, "Bia")) == 1
    end

    test "is forgotten when it has been away for long" do
      use_tool("leave_world")
      assert claimed?("Bia")
      :sys.replace_state(soul("Bia"), &%{&1 | gone_at: &1.gone_at - :timer.hours(2)})
      send(soul("Bia"), :look)
      until("forgotten", fn -> Soul.find("Bia") == nil and !claimed?("Bia") end)
      assert Registry.lookup(Agents.Names, "Bia") == []
      assert %{"you" => %{"name" => "Bia"}} = use_tool("enter_world")
    end
  end

  @tag roster: Path.join(System.tmp_dir!(), "agents-mcp-test-roster.json")
  test "characters in the world are played on after a restart of the service", %{
    world: world,
    gateway: gateway,
    roster: file
  } do
    on_exit(fn -> File.rm(file) end)
    enter(nil)
    assert [%{"name" => "Bia", "account" => 20}] = file |> File.read!() |> JSON.decode!()
    :ok = stop_supervised(:service)
    service(gateway, file)
    until("it is known again", fn -> Soul.find("Bia") != nil and claimed?("Bia") and Body.state("Bia") != nil end)
    # The session is lost, but there is only one character it can be.
    assert %{"stopped" => true} = use_tool("stop")
    assert Soul.wanted?("Bia")
    assert length(FakeWorld.did(world, "spawn")) == 1
  end

  test "a file that is broken is no reason to stay away", _ do
    file = Path.join(System.tmp_dir!(), "agents-mcp-test-broken.json")
    File.write!(file, "{")
    on_exit(fn -> File.rm(file) end)
    assert {:ok, %{names: names, souls: souls}} = Souls.init(file: file)
    assert names == %{}
    Supervisor.stop(souls)
  end

  # Asks for something, and leaves once `begun?`.
  defp hang_up(port, tool, arguments, begun?) do
    {:ok, socket} = :gen_tcp.connect(~c"127.0.0.1", port, [:binary, active: false])
    params = %{name: tool, arguments: arguments}
    call = JSON.encode!(%{jsonrpc: "2.0", id: 1, method: "tools/call", params: params})

    :ok =
      :gen_tcp.send(socket, [
        "POST /mcp HTTP/1.1\r\nhost: x\r\nauthorization: Bearer token-of-bia\r\ncontent-type: application/json\r\n",
        "accept: application/json, text/event-stream\r\ncontent-length: #{byte_size(call)}\r\n\r\n",
        call
      ])

    until("#{tool} began", begun?)
    :ok = :gen_tcp.close(socket)
  end

  defp soul(name), do: GenServer.whereis({:via, Registry, {Agents.Names, {:soul, String.downcase(name)}}})
end
