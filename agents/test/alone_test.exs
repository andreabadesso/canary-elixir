defmodule FakeModel do
  @moduledoc "A language model that says what the test wants; it tells the test what it was asked."
  @behaviour Plug
  import Plug.Conn

  def start(test, answer) do
    {:ok, server} =
      Bandit.start_link(plug: {__MODULE__, {test, answer}}, ip: {127, 0, 0, 1}, port: 0, startup_log: false)

    {:ok, {_, port}} = ThousandIsland.listener_info(server)
    "http://127.0.0.1:#{port}"
  end

  def says(text, cost \\ 0.001), do: %{choices: [%{message: %{content: text}}], usage: %{cost: cost}}

  @impl true
  def init(options), do: options

  @impl true
  def call(%{path_info: ["chat", "completions"]} = conn, {test, answer}) do
    {:ok, body, conn} = read_body(conn)
    body = JSON.decode!(body)
    send(test, {:asked, body, get_req_header(conn, "authorization")})

    case answer.(body) do
      status when is_integer(status) -> send_resp(conn, status, "no")
      reply -> send_resp(conn, 200, JSON.encode!(reply))
    end
  end
end

defmodule Agents.AloneTest do
  @moduledoc "The service without a gateway: it asks the model, answers for the parties and obeys the owner by itself."
  use ExUnit.Case
  import Eventually
  import ExUnit.CaptureLog
  require Logger
  alias Agents.{Ledger, Link, Model}

  @moduletag :tmp_dir
  @alone %{gateway: nil, key: "k"}

  setup_all do
    FakeAtlas.share(people: [{"Captain Bluebear", "ship", {101, 101, 7}}])
  end

  setup %{tmp_dir: directory} = context do
    key = Path.join(directory, "key")
    File.write!(key, "invented-key\n")

    says =
      case context[:says] do
        nil -> FakeModel.says(~s({"say": "Falou!", "do": "chat"}))
        :refusal -> 500
        :nonsense -> FakeModel.says("claro!", 0.002)
        :no_price -> %{choices: []}
      end

    url = FakeModel.start(self(), fn _ -> says end)
    before = for name <- [:model, :atlas], do: {name, Application.get_env(:canary_agents, name)}
    on_exit(fn -> for {name, value} <- before, do: Application.put_env(:canary_agents, name, value || []) end)
    model = [url: url, name: "invented/model", key_file: key, budget: 1.0, file: Path.join(directory, "players.json")]
    Application.put_env(:canary_agents, :model, model)
    Application.put_env(:canary_agents, :atlas, directory)

    start_supervised!({FakeAccounts, %{}})
    god = "/tmp/god-#{System.unique_integer([:positive])}.sock"
    on_exit(fn -> File.rm(god) end)
    settings = [players: context[:players] || 0, hour: fn -> 12 end, site: true, model: model, god: god]
    children = Agents.Application.children("k", nil, FakeAccounts, settings)
    start_supervised!(%{id: :service, start: {Supervisor, :start_link, [children, [strategy: :rest_for_one]]}})
    %{god: god}
  end

  defp packet(more), do: Map.merge(%{"key" => "k", "events" => [], "results" => [], "gone" => []}, more)
  defp say(more \\ %{}), do: Link.receive_packet(packet(more), 5_000)

  test "the model hears what the gateway would tell it, and the day pays for it" do
    assert %{"say" => "Falou!"} = Model.ask("Você é", "oi", @alone)
    assert_receive {:asked, body, ["Bearer invented-key"]}

    assert body == %{
             "model" => "invented/model",
             "temperature" => 0.9,
             "max_tokens" => 500,
             "usage" => %{"include" => true},
             "reasoning" => %{"enabled" => false},
             "response_format" => %{"type" => "json_object"},
             "messages" => [%{"role" => "system", "content" => "Você é"}, %{"role" => "user", "content" => "oi"}]
           }

    assert %{cost: 0.001, calls: 1} = Ledger.usage()
  end

  for {what, says, cost} <- [
        {"a refusal", :refusal, 0},
        {"nonsense", :nonsense, 0.002},
        {"an answer without its price", :no_price, 0.0005}
      ] do
    @tag says: says
    test "#{what} is no answer, costs what it costs, and the key is in no log" do
      Logger.put_module_level(Model, :warning)
      on_exit(fn -> Logger.delete_module_level(Model) end)
      log = capture_log(fn -> assert Model.ask("s", "p", @alone) == nil end)
      assert log =~ "[model] no answer" and not (log =~ "invented-key")
      assert %{cost: unquote(cost), calls: 1} = Ledger.usage()
    end
  end

  test "the world never waits for a gateway that is not there" do
    {time, []} = :timer.tc(fn -> say(%{"hello" => true}) end)
    assert time < 20_000
    # Nobody is there for the parties.
    asked = say(%{"calls" => [%{"op" => "party", "id" => 9}]})
    assert [%{op: "tell", args: %{id: 9, text: "[Party] Os companheiros" <> _}}] = asked
    assert :sys.get_state(Link).outbox == []
  end

  test "whom the gateway played and nobody takes over goes home after a minute" do
    Link.claim("Bia")
    say(%{"states" => [%{"id" => 5, "name" => "Ana"}, %{"id" => 6, "name" => "Bia"}]})
    assert %{5 => _} = strays = :sys.get_state(Link).strays
    assert map_size(strays) == 1
    :sys.replace_state(Link, &%{&1 | strays: %{5 => &1.strays[5] - 61_000}})
    orders = say_until_orders()
    assert [%{op: :stop, player: 5}, %{op: :despawn, player: 5, args: %{force: false}}] = orders
    # Not again at once, and not when somebody plays it.
    Process.sleep(1_200)
    assert say() == []
    Link.claim("Ana")
    say(%{"states" => [%{"id" => 5, "name" => "Ana"}]})
    assert :sys.get_state(Link).strays == %{}
  end

  defp say_until_orders, do: say_until_orders(40)

  defp say_until_orders(left) do
    case say() do
      [] when left > 0 -> Process.sleep(50) && say_until_orders(left - 1)
      orders -> orders
    end
  end

  test "the website is told what the day cost" do
    conn = Plug.Test.conn(:get, "/api/players") |> Agents.Router.call(key: Agents.Secret.new("k"), site: FakeAccounts)
    assert conn.status == 200

    assert %{"players" => 0, "cost" => 0, "calls" => 0, "budget" => 1, "thinking" => true} =
             JSON.decode!(conn.resp_body)
  end

  @tag players: 1
  test "a character answers with it" do
    world =
      start_supervised!({FakeWorld, creatures: [Map.put(FakeWorld.person("Ana", {0, 0}), "beside", "Zeca Trovao")]})

    until("the arrival", fn -> FakeWorld.body(world, "Zeca Trovao") && FakeWorld.did(world, "walk") != [] end)
    FakeWorld.says(world, "Ana", "oi, tudo bem?")
    until("the answer", 15_000, fn -> Enum.any?(FakeWorld.said(world), &(&1["text"] == "Falou!")) end)
  end

  # ---- orders of the owner

  defp god(socket, words) do
    request = Finch.build(:post, "http://god/", [], JSON.encode!(words), unix_socket: socket)
    {:ok, %{status: status, body: body}} = Finch.request(request, Agents.Http)
    {status, JSON.decode!(body)}
  end

  defp world_with(answers), do: start_supervised!({FakeWorld, answers: answers})

  test "only its owner opens the socket", %{god: god} do
    assert Bitwise.band(File.stat!(god).mode, 0o777) == 0o600
  end

  test "the owner's orders reach the world with names turned into what it understands", %{god: god} do
    world =
      world_with(%{
        "teleport" => fn
          %{"toPlayer" => who} when who != "Berta" -> {:error, "nobody with that name is in the world"}
          _ -> %{x: 1, y: 2, z: 7}
        end,
        "heal" => fn _ -> %{hp: 5} end,
        "give" => fn _ -> true end,
        "broadcast" => fn _ -> true end
      })

    until("the world", fn -> Link.online?() end)
    last = fn -> world |> FakeWorld.orders() |> List.last() |> Map.take(["op", "args"]) end

    assert god(god, ["heal", "Aldo"]) == {200, %{"ok" => true, "done" => %{"hp" => 5}}}
    assert {200, %{"ok" => true}} = god(god, ["teleport", "Aldo", "Berta"])
    assert last.() == %{"op" => "teleport", "args" => %{"player" => "Aldo", "toPlayer" => "Berta"}}
    assert {200, _} = god(god, ["teleport", "Aldo", "32369,32241,7"])
    assert last.()["args"] == %{"player" => "Aldo", "x" => 32369, "y" => 32241, "z" => 7}
    assert {200, %{"done" => there}} = god(god, ["teleport", "Aldo anda", "captain", "bluebear"])
    assert there == %{"x" => 1, "y" => 2, "z" => 7, "place" => "Captain Bluebear"}
    assert last.()["args"] == %{"player" => "Aldo anda", "x" => 101, "y" => 101, "z" => 7}
    assert {200, _} = god(god, ["give", "Aldo", "strong health potion", "100"])
    assert last.() == %{"op" => "give", "args" => %{"player" => "Aldo", "item" => 236, "count" => 100}}
    assert {200, _} = god(god, ["say", "O servidor", "reinicia"])
    assert last.() == %{"op" => "broadcast", "args" => %{"text" => "O servidor reinicia"}}

    for {words, error} <- [
          {["teleport", "Aldo", "nowhere at all"], "nobody with that name is in the world"},
          {["give", "Aldo", "no such thing"], ~s(no item is called "no such thing")},
          {["give", "Aldo", "meat", "99999"], "between 1 and 10000 at a time"},
          {["dance", "Aldo"], ~s(cannot do "dance" like that)}
        ],
        do: assert(god(god, words) == {400, %{"ok" => false, "error" => error}})

    for words <- [[], ["heal"], ["teleport"]], do: assert({400, %{"error" => "usage: " <> _}} = god(god, words))
  end

  test "says where its time goes, and serves meanwhile", %{god: god} do
    slow = Task.async(fn -> god(god, ["profile", "1"]) end)
    assert say() == []
    assert {200, %{"done" => %{"seconds" => 1, "cpuPercent" => _, "processes" => %{} = all}}} = Task.await(slow)
    assert map_size(all) > 0
  end
end
