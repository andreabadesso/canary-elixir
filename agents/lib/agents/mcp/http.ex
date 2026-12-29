defmodule Agents.Mcp.Http do
  @moduledoc """
  MCP over HTTP, as the gateway speaks it: every request stands on its own and brings the
  token of an account; the answers come as a stream of events, so that a long walk does
  not look like a dead connection.
  """
  import Plug.Conn
  alias Agents.Mcp.{Server, Signal, Text}
  alias Agents.Posted

  @versions ["2025-11-25", "2025-06-18", "2025-03-26", "2024-11-05", "2024-10-07"]
  @largest 4 * 1024 * 1024
  @most_messages 100
  # Something is said this often: proxies stay calm, and a client that has gone is noticed.
  @beat 5_000
  # In beats.
  @progress 2

  def versions, do: @versions

  @doc "`accounts` knows tokens, characters and notes, like `Agents.Mcp.Accounts`."
  def call(conn, accounts) do
    with {:ok, who} <- authenticate(conn, accounts),
         :ok <- posted(conn),
         :ok <- acceptable(conn),
         {:read, conn, body} <- read(conn) do
      # From here on with the connection as it is after the reading, see `Agents.Posted`.
      with {:ok, given} <- parse(body),
           {:ok, messages} <- messages(given),
           :ok <- version(conn, messages) do
        case Enum.filter(messages, &(is_map_key(&1, "id") and is_map_key(&1, "method"))) do
          [] -> send_resp(conn, 202, "")
          requests -> answer(conn, requests, Map.put(who, :accounts, accounts))
        end
      else
        {:refused, status, code, message} -> refuse(conn, status, code, message)
      end
    else
      {:refused, status, code, message} -> refuse(conn, status, code, message)
      :no_post -> conn |> put_resp_header("allow", "POST") |> send_resp(405, "")
    end
  end

  # ---- what comes in

  defp authenticate(conn, accounts) do
    with [said] <- get_req_header(conn, "authorization"),
         [_, token] <- Regex.run(~r/\ABearer (.+)\z/, said),
         # The token itself goes no further than this.
         hash = Base.encode16(:crypto.hash(:sha256, token), case: :lower),
         account when account != nil <- accounts.authenticate(hash) do
      {:ok, %{account: account, token: hash, pinned: fetch_query_params(conn).query_params["character"]}}
    else
      _ -> {:refused, 401, -32001, "Missing or unknown token. Register on the web page to get one."}
    end
  end

  defp posted(%{method: "POST"}), do: :ok
  defp posted(_), do: :no_post

  defp acceptable(conn) do
    accepted = conn |> get_req_header("accept") |> Enum.join(", ")
    kind = conn |> get_req_header("content-type") |> List.first("") |> String.split(";") |> hd()

    cond do
      not (accepted =~ "application/json" and accepted =~ "text/event-stream") ->
        {:refused, 406, -32000, "Not Acceptable: Client must accept both application/json and text/event-stream"}

      kind |> String.trim() |> String.downcase() != "application/json" ->
        {:refused, 415, -32000, "Unsupported Media Type: Content-Type must be application/json"}

      true ->
        :ok
    end
  end

  defp read(conn) do
    case Posted.read(conn, @largest) do
      {:ok, body, conn} -> {:read, conn, body}
      {:too_large, conn} -> {:read, conn, :too_large}
      {:broken, conn} -> {:read, conn, :broken}
    end
  end

  defp parse(:too_large),
    do: {:refused, 413, -32000, "Payload Too Large: Request body must not exceed #{@largest} bytes"}

  defp parse(:broken), do: {:refused, 400, -32700, "Parse error: Invalid JSON"}

  defp parse(body) do
    with {:error, _} <- JSON.decode(body), do: {:refused, 400, -32700, "Parse error: Invalid JSON"}
  end

  defp messages(given) when is_list(given) and length(given) > @most_messages,
    do: {:refused, 400, -32600, "Invalid Request: Batch must not exceed #{@most_messages} messages"}

  defp messages(given) do
    messages = if is_list(given), do: given, else: [given]

    cond do
      not Enum.all?(messages, &message?/1) ->
        {:refused, 400, -32700, "Parse error: Invalid JSON-RPC message"}

      length(messages) > 1 and Enum.any?(messages, &(&1["method"] == "initialize")) ->
        {:refused, 400, -32600, "Invalid Request: Only one initialization request is allowed"}

      true ->
        {:ok, messages}
    end
  end

  defp message?(%{"jsonrpc" => "2.0", "method" => method} = message) when is_binary(method) do
    id = Map.get(message, "id", 0)
    (is_binary(id) or is_integer(id)) and is_map(Map.get(message, "params", %{}))
  end

  defp message?(%{"jsonrpc" => "2.0", "id" => _} = message),
    do: is_map(message["result"]) or is_map(message["error"])

  defp message?(_), do: false

  defp version(conn, messages) do
    said = conn |> get_req_header("mcp-protocol-version") |> List.first()

    if said in [nil | @versions] or Enum.any?(messages, &(&1["method"] == "initialize")) do
      :ok
    else
      {:refused, 400, -32000,
       "Bad Request: Unsupported protocol version: #{said} (supported versions: #{Enum.join(@versions, ", ")})"}
    end
  end

  defp refuse(conn, status, code, message) do
    conn = if status == 401, do: put_resp_header(conn, "www-authenticate", "Bearer"), else: conn

    conn
    |> put_resp_content_type("application/json")
    |> send_resp(status, Text.encode(jsonrpc: "2.0", error: [code: code, message: message], id: :null))
  end

  # ---- what goes out

  defp answer(conn, requests, who) do
    me = self()

    tasks =
      for request <- requests, into: %{} do
        signal = Signal.new()

        task =
          Task.Supervisor.async_nolink(Agents.Tasks, fn ->
            Server.answer(request, Map.merge(who, %{signal: signal, there?: fn -> there?(me) end}))
          end)

        {task.ref, {request, signal}}
      end

    beat = Process.send_after(self(), :mcp_beat, @beat)

    conn
    |> put_resp_header("content-type", "text/event-stream")
    |> put_resp_header("cache-control", "no-cache, no-transform")
    |> put_resp_header("x-accel-buffering", "no")
    |> send_chunked(200)
    |> stream(tasks, {beat, 1})
  end

  @doc false
  # The next request on this connection must not find a beat of this one.
  def stream(conn, tasks, {beat, _}) when tasks == %{}, do: silent(conn, beat)

  def stream(conn, tasks, {beat, count} = beats) do
    {words, tasks, beats} =
      receive do
        {ref, reply} when is_map_key(tasks, ref) ->
          Process.demonitor(ref, [:flush])
          {event(reply), Map.delete(tasks, ref), beats}

        {:DOWN, ref, :process, _, _} when is_map_key(tasks, ref) ->
          {{request, _}, tasks} = Map.pop!(tasks, ref)
          {event(Server.broken(request)), tasks, beats}

        {:there?, pid, ref} ->
          {{:asked, pid, ref}, tasks, beats}

        :mcp_beat ->
          beat = Process.send_after(self(), :mcp_beat, @beat)
          {[": keepalive\n\n" | progress(tasks, count)], tasks, {beat, count + 1}}
      end

    case say(conn, words) do
      {:ok, conn} ->
        # By its full name: an answer may take minutes, and goes on with the newest code.
        __MODULE__.stream(conn, tasks, beats)

      {:error, _} ->
        # Nobody listens any more. Whoever still walks or waits ends by itself.
        for {ref, {_, signal}} <- tasks do
          Signal.give(signal, :gone)
          Process.demonitor(ref, [:flush])
        end

        silent(conn, beat)
    end
  end

  defp silent(conn, beat) do
    Process.cancel_timer(beat)

    receive do
      :mcp_beat -> conn
    after
      0 -> conn
    end
  end

  defp say(conn, {:asked, pid, ref}) do
    result = chunk(conn, ": here\n\n")
    send(pid, {ref, match?({:ok, _}, result)})
    result
  end

  defp say(conn, words), do: chunk(conn, words)

  @doc false
  # Whether the client still listens. The first words after it left may seem to arrive.
  def there?(stream) do
    ref = Process.monitor(stream)
    send(stream, {:there?, self(), ref})

    receive do
      {^ref, there?} ->
        Process.demonitor(ref, [:flush])
        there?

      {:DOWN, ^ref, _, _, _} ->
        false
    end
  end

  defp progress(tasks, beats) when rem(beats, @progress) == 0 do
    for {_, {%{"params" => %{"_meta" => %{"progressToken" => token}}}, _}} <- tasks do
      event(
        method: "notifications/progress",
        params: [progressToken: token, progress: div(beats, @progress)],
        jsonrpc: "2.0"
      )
    end
  end

  defp progress(_, _), do: []

  defp event(message), do: ["event: message\ndata: ", Text.encode(message), "\n\n"]
end
