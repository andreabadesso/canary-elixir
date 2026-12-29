defmodule FakeAgents do
  @moduledoc "Accounts of agents without a database: Ana has two characters, Bia has one, Caio has none."
  use Agent

  @characters [
    %{id: 1, name: "Ana Clara", level: 8, vocation: "knight", account: 10},
    %{id: 2, name: "Ana Velha", level: 40, vocation: "druid", account: 10},
    %{id: 3, name: "Bia", level: 8, vocation: "paladin", account: 20}
  ]
  @tokens %{"token-of-ana" => 10, "token-of-bia" => 20, "token-of-caio" => 30}

  def start_link(_), do: Agent.start_link(fn -> %{notes: %{}, routines: %{}, made: []} end, name: __MODULE__)

  def authenticate(hash) do
    Enum.find_value(@tokens, fn {token, account} ->
      Base.encode16(:crypto.hash(:sha256, token), case: :lower) == hash && account
    end)
  end

  defp everybody, do: @characters ++ Agent.get(__MODULE__, & &1.made)
  def characters(account), do: Enum.filter(everybody(), &(&1.account == account))
  def character_named(name), do: Enum.find(everybody(), &(String.downcase(&1.name) == String.downcase(name)))

  def create_character(_, "Bia", _, _), do: raise(Agents.Mcp.Refused, message: "that name is taken")

  def create_character(account, name, vocation, sex) do
    made = %{id: 9, name: name, level: 8, vocation: to_string(vocation), account: account}
    Agent.update(__MODULE__, &%{&1 | made: [Map.put(made, :sex, sex)]})
    made
  end

  def notes(id), do: Agent.get(__MODULE__, &Map.get(&1.notes, id, []))

  def save_note(id, topic, body) do
    others = List.keydelete(notes(id), topic, 0)
    notes = if body == "", do: others, else: [{topic, body} | others]
    Agent.update(__MODULE__, &put_in(&1.notes[id], notes))
  end

  def routines(id), do: Agent.get(__MODULE__, &Map.get(&1.routines, id, []))

  def save_routine(id, routine) do
    others = Enum.reject(routines(id), &(&1.name == routine.name))
    Agent.update(__MODULE__, &put_in(&1.routines[id], Enum.sort_by([routine | others], fn one -> one.name end)))
  end

  def delete_routine(id, name) do
    there? = Enum.any?(routines(id), &(&1.name == name))

    Agent.update(
      __MODULE__,
      &put_in(&1.routines[id], Enum.reject(&1.routines[id] || [], fn one -> one.name == name end))
    )

    there?
  end
end

defmodule Agents.McpCase do
  @moduledoc "The service with its door for agents, on the field of `FakeWorld`, and a client that knocks."
  use ExUnit.CaseTemplate
  import Eventually

  using do
    quote do
      import Agents.McpCase
      import Eventually
    end
  end

  setup_all do
    # A ladder and a hole to climb, and somebody who looks after money.
    links = [
      {"ladder", {104, 104, 7}, {104, 105, 6}},
      {"step", {106, 104, 7}, {106, 104, 6}},
      {"rope", {108, 104, 7}, {108, 105, 6}}
    ]

    FakeAtlas.share(links: links, people: [{"Naji", "banker", {103, 98, 7}}, {"Luna", nil, {118, 126, 7}}])
  end

  setup context do
    gateway =
      FakeGateway.start(%{
        "bridge" => fn _ -> %{commands: []} end,
        "audience" => fn _ -> %{companions: [], watched: false} end
      })

    start_supervised!({FakeAccounts, %{}})
    start_supervised!(FakeAgents)
    service(gateway, context[:roster], context[:parties], context[:sandbox_at], context[:site])
    creatures = context[:creatures] || []
    world = start_supervised!({FakeWorld, creatures: creatures})
    until("the world", fn -> FakeWorld.orders(world) == [] and connected?() end)
    for {op, answer} <- quiet(), do: FakeWorld.answers(world, op, fn _ -> answer end)

    door =
      start_supervised!(
        {Bandit,
         plug: {Agents.Router, key: Agents.Secret.new("k"), mcp: FakeAgents, site: context[:site] && FakeAgents},
         ip: {127, 0, 0, 1},
         port: 0,
         startup_log: false},
        id: :door
      )

    {:ok, {_, port}} = ThousandIsland.listener_info(door)
    Process.put(:door, "http://127.0.0.1:#{port}/mcp")
    %{world: world, gateway: gateway, port: port}
  end

  def service(gateway, file \\ nil, parties \\ nil, sandbox \\ nil, site \\ nil) do
    options = [mcp: [file: file, accounts: FakeAgents, routines: sandbox], parties: parties, site: site]
    children = Agents.Application.children("k", gateway.url, FakeAccounts, options)
    start_supervised!(%{id: :service, start: {Supervisor, :start_link, [children, [strategy: :rest_for_one]]}})
  end

  defp connected?, do: :sys.get_state(Agents.Link).world_at != nil

  # A place where nothing lies and nothing is open, and somebody without friends or spells.
  defp quiet do
    %{"scan" => %{"items" => []}, "windows" => [], "skills" => %{}, "spells" => [], "party" => %{"members" => []}}
  end

  # ---- the client

  @doc "The answer to a request with a body: `{status, headers, text}`."
  def post(body, options \\ []) do
    headers =
      [
        {"accept", "application/json, text/event-stream"},
        {"content-type", "application/json"},
        {"authorization", "Bearer #{options[:token] || "token-of-bia"}"}
      ]
      |> Map.new()
      |> Map.merge(Map.new(options[:headers] || %{}))
      |> Enum.filter(&elem(&1, 1))

    body = if is_binary(body), do: body, else: JSON.encode!(body)
    url = Process.get(:door) <> (options[:query] || "")
    request = Finch.build(options[:method] || :post, url, headers, body)
    {:ok, answer} = Finch.request(request, Agents.Http, receive_timeout: 60_000)
    {answer.status, Map.new(answer.headers), answer.body}
  end

  @doc "What came back over the stream, message by message."
  def events(text), do: for("data: " <> data <- String.split(text, "\n"), do: JSON.decode!(data))

  @doc "The result of a method."
  def ask(method, params \\ %{}, options \\ []) do
    {200, _, text} = post(%{jsonrpc: "2.0", id: 1, method: method, params: params}, options)
    [%{"id" => 1, "jsonrpc" => "2.0"} = answer] = Enum.filter(events(text), & &1["id"])
    answer["result"] || answer["error"]
  end

  @doc "What a tool answered, `{:error, text}` when it refused."
  def use_tool(name, arguments \\ %{}, options \\ []) do
    %{"content" => [%{"type" => "text", "text" => text}], "isError" => wrong?} =
      ask("tools/call", %{name: name, arguments: arguments}, options)

    said = with {:error, _} <- JSON.decode(text), do: text, else: ({:ok, said} -> said)
    if wrong?, do: {:error, said}, else: said
  end

  @doc "The same in a process of its own."
  def meanwhile(name, arguments \\ %{}, options \\ []) do
    door = Process.get(:door)

    Task.async(fn ->
      Process.put(:door, door)
      use_tool(name, arguments, options)
    end)
  end

  @doc "Bia comes into the world."
  def enter(_) do
    assert %{"you" => %{"name" => "Bia"}} = use_tool("enter_world")
    :ok
  end

  def at(world, name \\ "Bia"), do: FakeWorld.body(world, name)["pos"] |> Agents.Spot.at()
  def npc(id, name, {x, y}), do: %{"id" => id, "kind" => "npc", "name" => name, "x" => x, "y" => y, "z" => 7}
  def text(world, type, text), do: FakeWorld.happens(world, "Bia", %{"kind" => "text", "type" => type, "text" => text})
end
