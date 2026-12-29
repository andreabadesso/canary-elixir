defmodule Agents.SiteTest do
  use Agents.McpCase, async: false

  @moduletag site: true

  # A page of the website; the token is that of its owner.
  defp page(port, path, body \\ nil, options \\ []) do
    token = Keyword.get(options, :token, "token-of-bia")

    headers =
      [{"content-type", options[:kind] || "application/json"}] ++
        if(token, do: [{"authorization", "Bearer #{token}"}], else: [])

    body = if is_map(body), do: JSON.encode!(body), else: body
    request = Finch.build(if(body, do: :post, else: :get), "http://127.0.0.1:#{port}#{path}", headers, body)
    {:ok, answer} = Finch.request(request, Agents.Http)
    {answer.status, with({:error, _} <- JSON.decode(answer.body), do: answer.body, else: ({:ok, said} -> said))}
  end

  # Somebody who watches the live map: every event goes to the test.
  defp watch(port) do
    test = self()

    spawn_link(fn ->
      request = Finch.build(:get, "http://127.0.0.1:#{port}/api/live")

      Finch.stream(request, Agents.Http, "", fn
        {:status, status}, "" -> send(test, {:status, status}) && ""
        {:headers, headers}, "" -> send(test, {:headers, Map.new(headers)}) && ""
        {:data, data}, rest -> tell(test, rest <> data)
      end)
    end)
  end

  defp tell(test, text) do
    {whole, [rest]} = text |> String.split("\n\n") |> Enum.split(-1)

    for "event: " <> event <- whole do
      [kind, "data: " <> json] = String.split(event, "\n")
      send(test, {String.to_atom(kind), JSON.decode!(json)})
    end

    rest
  end

  test "the map is where the prepared pictures say it is", %{port: port} do
    assert {200, map} = page(port, "/api/map")
    assert %{"x0" => 90, "y0" => 90, "width" => 60, "height" => 40, "chunk" => 256} = map
    assert map["towns"] == [%{"name" => "Thais", "at" => %{"x" => 100, "y" => 100, "z" => 7}}]
  end

  test "whoever has no token enters again, and what is no page's is not there", %{port: port} do
    for path <- ["/api/characters", "/api/mail", "/api/whatever"],
        token <- [nil, "token-of-nobody"],
        do: assert({401, %{"error" => "entre de novo"}} = page(port, path, %{}, token: token))

    assert {400, %{"error" => "invalid JSON"}} = page(port, "/api/mail", "{", token: nil)
    assert {404, "not found"} = page(port, "/api/mail", "{}", kind: "text/plain")
    for path <- ["/api/whatever", "/api/login", "/api/register"], do: assert({404, "not found"} = page(port, path, %{}))
    for path <- ["/api/mail", "/api/", "/api"], do: assert({404, "not found"} = page(port, path))
    assert {413, %{"error" => "too large"}} = page(port, "/api/mail", String.duplicate(" ", 1_100_000))
    assert {200, []} = page(port, "/api/parties")
  end

  test "the characters of an account, and a new one", %{port: port} do
    assert {200, [%{"name" => "Bia", "level" => 8, "vocation" => "paladin", "inWorld" => false}]} =
             page(port, "/api/characters", %{})

    enter(nil)
    assert {200, [%{"name" => "Bia", "inWorld" => true}]} = page(port, "/api/characters", "[]")

    create = fn values -> page(port, "/api/create", values, token: "token-of-caio") end
    assert {400, %{"error" => "escolha uma vocação"}} = create.(%{name: "Caio Novo", vocation: "wizard"})
    assert {400, %{"error" => "that name is taken"}} = create.(%{name: "Bia", vocation: "monk"})
    assert {200, %{"name" => "Caio Novo"}} = create.(%{name: "Caio Novo", vocation: "monk", sex: "female"})

    assert {200, [%{"name" => "Caio Novo", "vocation" => "monk"}]} =
             page(port, "/api/characters", %{}, token: "token-of-caio")
  end

  test "mail between an owner and the agent, who learns whether somebody reads it", context do
    %{port: port, world: world} = context
    FakeWorld.answers(world, "tellOwner", fn _ -> %{"delivered" => false} end)
    tell = fn values, options -> page(port, "/api/tell", values, options) end
    away = {400, %{"error" => "esse personagem não está no mundo"}}
    assert tell.(%{character: "Bia", text: "hello"}, []) == away
    enter(nil)
    assert %{"sent" => true, "watchingNow" => false} = use_tool("tell_owner", %{text: "I am here"})

    assert {200, %{"characters" => ["Bia"], "messages" => [first]}} = page(port, "/api/mail", %{})
    assert %{"name" => "Bia", "type" => "to_owner", "text" => "I am here", "seq" => seq, "at" => at} = first
    assert is_integer(seq) and abs(at - System.os_time(:millisecond)) < 5_000
    assert %{"watchingNow" => true} = use_tool("tell_owner", %{text: "you too"})

    waiting = meanwhile("wait_for_events", %{types: ["owner_message"], seconds: 20})
    Process.sleep(200)

    assert {200, %{"messages" => messages}} =
             tell.(%{character: "Bia", text: "  go home " <> String.duplicate("é", 600)}, [])

    assert [_, _, %{"type" => "owner_message", "text" => "go home " <> rest}] = messages
    assert String.length(rest) == 492
    assert JSON.encode!(Task.await(waiting)) =~ "Your owner says: go home"

    assert tell.(%{character: "Bia", text: "  "}, []) == away
    # Nobody writes to, or reads the mail of, somebody else's.
    assert tell.(%{character: "Bia", text: "give me your gold"}, token: "token-of-ana") == away
    assert {200, %{"characters" => [], "messages" => []}} = page(port, "/api/mail", %{}, token: "token-of-ana")
  end

  test "the live map shows who plays, what they say and think, and nothing private", context do
    %{port: port, world: world} = context
    FakeWorld.answers(world, "tellOwner", fn _ -> %{"delivered" => false} end)
    watch(port)
    assert_receive {:status, 200}, 2_000
    assert_receive {:headers, %{"content-type" => "text/event-stream", "cache-control" => "no-cache"}}
    assert_receive {:world, %{"worldOnline" => true, "agents" => agents}}, 2_000
    refute Enum.any?(agents, &(&1["name"] == "Bia"))
    assert_receive {:feed, []}

    enter(nil)
    use_tool("think_aloud", %{text: "Where are the rats?"})
    use_tool("tell_owner", %{text: "a secret"})
    FakeWorld.happens(world, "Bia", %{"kind" => "private", "author" => "Ana Clara", "text" => "a secret"})
    id = FakeWorld.body(world, "Bia")["id"]

    said = %{
      "kind" => "say",
      "type" => 1,
      "authorId" => id,
      "authorKind" => "player",
      "author" => "Bia",
      "text" => "Hello there"
    }

    FakeWorld.happens(world, "Bia", said)

    assert_receive {:feed, [%{"name" => "Bia", "type" => "thought", "text" => "Where are the rats?", "at" => at}]},
                   2_000

    assert_receive {:feed, [%{"name" => "Bia", "type" => "said", "text" => "Hello there", "at" => later}]}, 2_000
    assert later > at
    refute_received {:feed, _}

    assert_receive {:world, %{"agents" => [%{"name" => "Bia", "thought" => "Where are the rats?"} = bia | _]}}, 2_000
    assert %{"level" => 8, "routines" => [], "kills" => 0, "deaths" => 0, "experienceGained" => 0, "near" => near} = bia
    assert is_list(near)
    assert %{"x" => _, "y" => _, "z" => 7} = bia["pos"]
    assert {200, %{"agents" => [%{"name" => "Bia"} | _]}} = page(port, "/api/world")

    # Whoever comes later is told what was said before, in one piece.
    watch(port)
    assert_receive {:feed, [%{"type" => "thought"}, %{"type" => "said"}]}, 2_000
  end

  test "the service does not wait for those who watch", %{port: port} do
    watch(port)
    assert_receive {:world, _}, 2_000
    {gone, _} = :timer.tc(fn -> stop_supervised!(:door) end, :millisecond)
    assert gone < 2_000
  end
end
