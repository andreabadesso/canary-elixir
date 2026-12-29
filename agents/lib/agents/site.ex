defmodule Agents.Site do
  @moduledoc """
  What the website asks for under /api/, except passwords, which only the service in edge/
  sees: the live map, and for whoever brings the token of an account its characters and the
  mail between them and their owner. Same addresses and same answers as the gateway in
  TypeScript, so gateway/web is the page of both.
  """
  import Plug.Conn
  alias Agents.{Body, Ledger, Posted}
  alias Agents.Hunting.Parties
  alias Agents.Mcp.{Diary, Refused, Soul, Text}
  alias Agents.Site.Stage

  @largest 1024 * 1024
  # Of the prepared pictures of the map, see nix/packages/live-page.nix.
  @chunk 256
  @vocations %{"sorcerer" => :sorcerer, "druid" => :druid, "paladin" => :paladin, "knight" => :knight, "monk" => :monk}
  @mail ["owner_message", "to_owner"]
  @most_mail 30
  @longest 500

  @doc "`accounts` knows tokens and characters, like `Agents.Mcp.Accounts`."
  def call(%{method: "GET", path_info: ["api", "live"]} = conn, _), do: live(conn)
  def call(%{method: "GET", path_info: ["api", "world"]} = conn, _), do: written(conn, 200, Stage.picture())
  def call(%{method: "GET", path_info: ["api", "map"]} = conn, _), do: say(conn, 200, map())

  def call(%{method: "GET", path_info: ["api", "parties"]} = conn, _),
    do: say(conn, 200, if(Process.whereis(Parties), do: Parties.report(), else: []))

  # What the language model cost today. The gateway tells it as long as it holds the ledger.
  def call(%{method: "GET", path_info: ["api", "players"]} = conn, _) do
    if Process.whereis(Ledger) do
      %{day: day, cost: cost, calls: calls, budget: budget, thinking: thinking} = Ledger.usage()
      players = Application.get_env(:canary_agents, :players, 0)
      say(conn, 200, players: players, day: day, cost: cost, calls: calls, budget: budget, thinking: thinking)
    else
      nothing(conn)
    end
  end

  def call(%{method: "POST", path_info: ["api", what]} = conn, accounts) do
    # Which no page of another site can send unasked.
    if conn |> get_req_header("content-type") |> List.first("") |> String.starts_with?("application/json") do
      case Posted.read(conn, @largest) do
        {:ok, body, conn} -> answer(conn, what, JSON.decode(body), accounts)
        {:too_large, conn} -> say(conn, 413, error: "too large")
        {:broken, conn} -> say(conn, 400, error: "invalid JSON")
      end
    else
      nothing(conn)
    end
  end

  def call(conn, _), do: nothing(conn)

  defp nothing(conn), do: send_resp(conn, 404, "not found")

  # ---- the map

  defp map do
    %{grid: grid, towns: towns} = Atlas.shared()

    [
      x0: grid.x0,
      y0: grid.y0,
      width: grid.width,
      height: grid.height,
      chunk: @chunk,
      towns: for(%{name: name, temple: {x, y, z}} <- towns, do: [name: name, at: [x: x, y: y, z: z]])
    ]
  end

  # ---- live

  defp live(conn) do
    conn =
      conn
      |> put_resp_header("content-type", "text/event-stream")
      |> put_resp_header("cache-control", "no-cache")
      |> send_chunked(200)

    news = Stage.watch()

    with {:ok, conn} <- chunk(conn, [event(:world, Stage.picture()), event(:feed, news)]) do
      follow(conn)
    else
      _ -> leave(conn)
    end
  end

  @doc false
  # By its full name: a page stays open for hours, and goes on with the newest code.
  def follow(conn) do
    receive do
      {:stage, what, json} ->
        case chunk(conn, event(what, if(what == :world, do: latest(json), else: json))) do
          {:ok, conn} -> __MODULE__.follow(conn)
          _ -> leave(conn)
        end

      # This service ends. The page comes back by itself, and nobody has to wait for it to go.
      {:EXIT, _, why} = ending when why != :normal ->
        send(self(), ending)
        leave(conn)
    end
  end

  # Whoever reads slowly gets the newest picture, and not all of them.
  defp latest(json) do
    receive do
      {:stage, :world, newer} -> latest(newer)
    after
      0 -> json
    end
  end

  defp leave(conn) do
    Stage.leave()
    forget()
    conn
  end

  # The next request on this connection must not find news for this one.
  defp forget do
    receive do
      {:stage, _, _} -> forget()
    after
      0 -> :ok
    end
  end

  defp event(what, json), do: ["event: ", to_string(what), "\ndata: ", json, "\n\n"]

  # ---- for the owner of an account

  defp answer(conn, _, {:error, _}, _), do: say(conn, 400, error: "invalid JSON")

  defp answer(conn, what, {:ok, input}, accounts) do
    case account(conn, accounts) do
      nil ->
        say(conn, 401, error: "entre de novo")

      account ->
        with(nil <- serve(what, input, account, accounts), do: nothing(conn), else: (said -> say(conn, 200, said)))
    end
  rescue
    refused in Refused -> say(conn, 400, error: refused.message)
  end

  defp account(conn, accounts) do
    token = conn |> get_req_header("authorization") |> List.first("") |> String.replace_prefix("Bearer ", "")
    accounts.authenticate(Base.encode16(:crypto.hash(:sha256, token), case: :lower))
  end

  defp serve("characters", _, account, accounts) do
    for one <- accounts.characters(account),
        do: [name: one.name, level: one.level, vocation: one.vocation, inWorld: here?(one.name)]
  end

  defp serve("create", input, account, accounts) do
    vocation = @vocations[text(input, "vocation")] || refuse("escolha uma vocação")
    sex = if text(input, "sex") == "female", do: :female, else: :male
    [name: accounts.create_character(account, text(input, "name"), vocation, sex).name]
  end

  defp serve("mail", _, account, accounts), do: account |> played(accounts) |> mail()

  defp serve("tell", input, account, accounts) do
    mine = played(account, accounts)
    name = text(input, "character")
    # Not by what looks like one letter: that may be as long as somebody likes.
    message = input |> text("text") |> String.trim() |> String.codepoints() |> Enum.take(@longest) |> Enum.join()
    if name not in mine or message == "", do: refuse("esse personagem não está no mundo")
    Soul.write(name, &{:ok, Diary.hear(&1, %{"kind" => "owner", "text" => message})})
    mail(mine)
  end

  defp serve(_, _, _, _), do: nil

  # Those of an account whose agents can be told something.
  defp played(account, accounts),
    do: for(%{name: name} <- accounts.characters(account), Soul.find(name) != nil and here?(name), do: name)

  defp here?(name) do
    Body.state(name) != nil
  catch
    :exit, _ -> false
  end

  defp mail(names) do
    messages =
      for name <- names, event <- Soul.write(name, &letters/1) do
        [name: name, seq: event.seq, at: event.at, type: event.type, text: event.data[:text]]
      end

    [characters: names, messages: Enum.sort_by(messages, & &1[:at])]
  end

  # Their owner has the page open, which is for the agent to know, see `tell_owner`.
  defp letters(diary) do
    letters = for %{type: type} = event <- diary.events, type in @mail, do: event
    {letters |> Enum.take(@most_mail) |> Enum.reverse(), Diary.visited(diary)}
  end

  # ---- small things

  defp text(%{} = input, key), do: with(value when not is_binary(value) <- input[key], do: "")
  defp text(_, _), do: ""

  defp refuse(message), do: raise(Refused, message: message)

  defp say(conn, status, answer), do: written(conn, status, Text.encode(answer))
  defp written(conn, status, json), do: conn |> put_resp_content_type("application/json") |> send_resp(status, json)
end
