defmodule Agents.Mcp.HttpTest do
  use Agents.McpCase

  @hello %{protocolVersion: "2025-06-18", capabilities: %{}, clientInfo: %{name: "test", version: "1"}}
  @spoken Path.join(__DIR__, "spoken.json") |> File.read!() |> JSON.decode!()
  # What only the gateway offers so far. A tool that is ported has to leave this list.
  @missing []

  # ---- word for word what the gateway says (gateway/test/mcp.test.ts writes it down)

  test "introduces itself like the gateway" do
    assert ask("initialize", @hello) == @spoken["initialize"]
    assert ask("initialize", %{@hello | protocolVersion: "1999-01-01"})["protocolVersion"] == "2025-11-25"
  end

  test "offers the tools of the gateway, with the same words, schemas and order" do
    theirs = Enum.reject(@spoken["tools"], &(&1["name"] in @missing))
    ours = ask("tools/list")["tools"]
    assert Enum.map(ours, & &1["name"]) == Enum.map(theirs, & &1["name"])
    for {our, their} <- Enum.zip(ours, theirs), do: assert(our == their)
    assert length(ours) + length(@missing) == length(@spoken["tools"])
    pinned = ask("tools/list", %{}, query: "?character=Bia")["tools"]
    assert pinned == Enum.reject(ours, &(&1["name"] == "create_character"))
  end

  test "refuses wrong arguments in the same words" do
    for %{"name" => name, "arguments" => given, "result" => result} <- @spoken["refusals"], name not in @missing do
      assert ask("tools/call", %{name: name, arguments: given}) == result
    end
  end

  # ---- who may knock, and how

  test "routines are told the same and can do the same" do
    assert ask("tools/call", %{name: "routine_guide", arguments: %{}}) == @spoken["guide"]
    assert Enum.sort(Agents.Mcp.Tools.act_names() ++ @missing) == Enum.sort(@spoken["actions"])
  end

  test "knows accounts by their token, and says nothing to others" do
    body = %{jsonrpc: "2.0", id: 1, method: "tools/list"}

    for headers <- [
          %{"authorization" => nil},
          %{"authorization" => "Bearer wrong"},
          %{"authorization" => "token-of-bia"}
        ] do
      assert {401, %{"www-authenticate" => "Bearer"}, text} = post(body, headers: headers)
      assert %{"id" => nil, "error" => %{"code" => -32001}} = JSON.decode!(text)
      refute text =~ "wrong"
    end

    assert {405, %{"allow" => "POST"}, ""} = post("", method: :get)
    assert {401, _, _} = post("", method: :get, token: "wrong")
  end

  test "refuses what is not MCP" do
    list = %{jsonrpc: "2.0", id: 1, method: "tools/list"}

    for {status, code, body, headers} <- [
          {406, -32000, list, %{"accept" => "application/json"}},
          {415, -32000, list, %{"content-type" => "text/plain"}},
          {400, -32700, "{", %{}},
          {400, -32700, "null", %{}},
          {400, -32700, %{method: "tools/list", id: 1}, %{}},
          {400, -32700, %{jsonrpc: "2.0", id: 1.5, method: "ping"}, %{}},
          {400, -32600, List.duplicate(list, 101), %{}},
          {400, -32600, [list, %{jsonrpc: "2.0", id: 2, method: "initialize", params: @hello}], %{}},
          {400, -32000, list, %{"mcp-protocol-version" => "1999-01-01"}},
          {413, -32000, String.duplicate(" ", 4 * 1024 * 1024 + 1), %{}}
        ] do
      assert {^status, _, text} = post(body, headers: headers)
      assert %{"jsonrpc" => "2.0", "id" => nil, "error" => %{"code" => ^code}} = JSON.decode!(text)
    end
  end

  # A client may send the body after the headers and keep the connection: what it asks next begins where that ended.
  test "a refusal leaves the connection fit for the next request" do
    list = JSON.encode!(%{jsonrpc: "2.0", id: 1, method: "tools/list"})
    batch = JSON.encode!(List.duplicate(%{jsonrpc: "2.0", id: 1, method: "ping"}, 101))
    socket = knock()

    for {status, body, more} <- [
          {400, "{", []},
          {400, batch, []},
          {400, list, [{"mcp-protocol-version", "1999-01-01"}]},
          {415, list, [{"content-type", "text/plain"}]},
          {413, String.duplicate(" ", 4 * 1024 * 1024 + 1), []},
          {413, String.duplicate(" ", 20 * 1024 * 1024), []},
          {200, list, []}
        ] do
      send_slowly(socket, body, more)
      assert {:ok, {:http_response, _, answered, _}} = :gen_tcp.recv(socket, 0, 5_000)
      assert {byte_size(body), answered} == {byte_size(body), status}
      if status != 200, do: finish_reading(socket, 0)
    end
  end

  defp knock do
    %{host: host, port: port} = URI.parse(Process.get(:door))
    options = [:binary, active: false, packet: :http_bin, nodelay: true]
    {:ok, socket} = :gen_tcp.connect(to_charlist(host), port, options)
    socket
  end

  defp send_slowly(socket, body, more) do
    headers =
      %{
        "host" => "here",
        "accept" => "application/json, text/event-stream",
        "content-type" => "application/json",
        "authorization" => "Bearer token-of-bia",
        "content-length" => byte_size(body)
      }
      |> Map.merge(Map.new(more))

    %{path: path} = URI.parse(Process.get(:door))
    :ok = :gen_tcp.send(socket, ["POST #{path} HTTP/1.1\r\n", for({k, v} <- headers, do: "#{k}: #{v}\r\n"), "\r\n"])
    Process.sleep(50)
    :ok = :gen_tcp.send(socket, body)
  end

  defp finish_reading(socket, length) do
    case :gen_tcp.recv(socket, 0, 5_000) do
      {:ok, {:http_header, _, :"Content-Length", _, length}} ->
        finish_reading(socket, String.to_integer(length))

      {:ok, {:http_header, _, _, _, _}} ->
        finish_reading(socket, length)

      {:ok, :http_eoh} ->
        :ok = :inet.setopts(socket, packet: :raw)
        {:ok, _} = :gen_tcp.recv(socket, length, 5_000)
        :ok = :inet.setopts(socket, packet: :http_bin)
    end
  end

  test "answers in a stream, one message or several" do
    list = %{jsonrpc: "2.0", id: "a", method: "tools/list"}
    assert {200, headers, text} = post(list, headers: %{"mcp-protocol-version" => "2025-06-18"})
    assert %{"content-type" => "text/event-stream", "cache-control" => "no-cache, no-transform"} = headers
    assert String.starts_with?(text, "event: message\ndata: {") and String.ends_with?(text, "}\n\n")
    assert [%{"id" => "a"}] = events(text)

    assert {200, _, text} =
             post([list, %{jsonrpc: "2.0", id: 2, method: "ping"}, %{jsonrpc: "2.0", id: 3, method: "x"}])

    answers = Map.new(events(text), &{&1["id"], &1})
    assert %{"result" => %{"tools" => [_ | _]}} = answers["a"]
    assert %{"result" => empty} = answers[2]
    assert empty == %{}
    assert %{"error" => %{"code" => -32601, "message" => "Method not found"}} = answers[3]

    assert {202, _, ""} = post(%{jsonrpc: "2.0", method: "notifications/initialized"})
  end

  test "the bridge is for the world alone, and without the switch there is no door" do
    plug = fn options, path -> Plug.Test.conn(:post, path, "{}") |> Agents.Router.call(options) end
    assert plug.([key: Agents.Secret.new("k"), mcp: false], "/mcp").status == 404
    assert plug.([key: Agents.Secret.new("k"), mcp: FakeAgents], "/mcp").status == 401
    assert plug.([key: Agents.Secret.new("k"), mcp: FakeAgents], "/bridge").status == 403
  end

  test "keeps a long call alive and tells of its progress" do
    enter(nil)
    params = %{name: "wait_for_events", arguments: %{seconds: 11}, _meta: %{progressToken: "p"}}
    assert {200, _, text} = post(%{jsonrpc: "2.0", id: 1, method: "tools/call", params: params})
    assert text =~ ": keepalive\n\n"
    assert [%{"method" => "notifications/progress", "params" => progress}, %{"id" => 1}] = events(text)
    assert progress == %{"progressToken" => "p", "progress" => 1}
    # The connection is good for another request.
    assert ask("ping") == %{}
  end
end
