defmodule Agents.LinkTest do
  use ExUnit.Case
  import Plug.Test
  import Eventually
  alias Agents.Link

  setup do
    gateway = FakeGateway.start(%{"bridge" => fn _ -> %{commands: []} end})
    start_supervised!({Finch, name: Agents.Http})
    start_supervised!({Task.Supervisor, name: Agents.Tasks})
    start_supervised!({Link, key: "k", gateway: gateway.url})
    %{gateway: gateway}
  end

  defp packet(more \\ %{}), do: Map.merge(%{"key" => "k", "events" => [], "results" => [], "gone" => []}, more)
  defp say(more \\ %{}), do: Link.receive_packet(packet(more), 5_000)
  # A character of ours, played by the test.
  defp own do
    :ok = Link.own_character("Frei")
    :ok = Link.own_call("bless")
  end

  test "the gateway hears everything that is not ours, and its orders come back in the same answer", %{gateway: gateway} do
    own()

    FakeGateway.answer(gateway, "bridge", fn _ ->
      %{commands: [%{id: 1, op: "say", player: 5, args: %{text: "olá"}}]}
    end)

    commands =
      say(%{
        "states" => [%{"id" => 5, "name" => "Ana"}, %{"id" => 7, "name" => "Frei", "hp" => 1}],
        "events" => [
          %{"player" => 7, "name" => "Frei", "text" => "a"},
          %{"player" => 5, "name" => "Ana", "text" => "b"}
        ],
        "calls" => [%{"op" => "party", "id" => 9}, %{"op" => "bless", "id" => 9}],
        "gone" => [7, 5]
      })

    assert [%{"id" => 1, "op" => "say", "args" => %{"text" => "olá"}}] = commands
    assert_received {:state, %{"id" => 7}}
    assert_received {:event, %{"text" => "a"}}
    assert_received {:call, %{"op" => "bless"}}
    assert_received :gone

    assert [
             %{
               "states" => [%{"id" => 5}],
               "events" => [%{"text" => "b"}],
               "calls" => [%{"op" => "party"}],
               "gone" => [5]
             }
           ] =
             FakeGateway.heard(gateway)
  end

  test "each answer goes to whoever gave the order", %{gateway: gateway} do
    say()
    ours = Task.async(fn -> Link.order("where", %{id: 9}) end)
    Process.sleep(20)
    FakeGateway.answer(gateway, "bridge", fn _ -> %{commands: [%{id: 1, op: "x", args: %{}}]} end)
    assert [%{"id" => 1}, %{id: id, op: "where"}] = say()
    FakeGateway.answer(gateway, "bridge", fn _ -> %{commands: []} end)

    say(%{
      "results" => [
        %{"id" => id, "ok" => true, "data" => %{"x" => 1}},
        %{"id" => 1, "ok" => false, "error" => "no"},
        %{"id" => "older-1", "ok" => true}
      ]
    })

    assert Task.await(ours) == {:ok, %{"x" => 1}}
    assert List.last(FakeGateway.heard(gateway))["results"] == [%{"id" => 1, "ok" => false, "error" => "no"}]
  end

  test "the world waits a moment for those who decide in every round, and not for long" do
    own()
    test = self()
    states = %{"states" => [%{"id" => 7, "name" => "Frei"}]}

    mind =
      spawn_link(fn ->
        :ok = Link.think()
        send(test, :ready)

        for _ <- 1..2 do
          receive do: ({:round, number, names} -> send(test, {:names, names}) && Process.sleep(8) && decide(number))
        end

        # And then it thinks forever.
        Process.sleep(:infinity)
      end)

    assert_receive :ready
    # Longer than the gateway takes, and still in the same answer; both times.
    for _ <- 1..2, do: assert([%{op: "attack", player: 7}] = say(states))
    assert_received {:names, ["Frei"]}
    # Nobody has to decide about nothing.
    assert {fast, []} = :timer.tc(fn -> say() end)
    assert {slow, []} = :timer.tc(fn -> say(states) end)
    assert fast < 20_000 and slow in 20_000..150_000
    Process.unlink(mind)
    Process.exit(mind, :kill)
    until("nobody deciding any more", fn -> elem(:timer.tc(fn -> say(states) end), 0) < 20_000 end)
  end

  defp decide(number) do
    Link.send_order("attack", %{creature: 1}, 7)
    Link.thought(number)
  end

  test "a slow gateway does not hold the world up, and nothing it says is lost", %{gateway: gateway} do
    FakeGateway.answer(gateway, "bridge", fn %{"events" => events} ->
      Process.sleep(if match?([%{"n" => 1}], events), do: 700, else: :rand.uniform(60))
      %{commands: Enum.map(events, &%{id: &1["n"], op: "x", args: %{}})}
    end)

    asked =
      for n <- 1..40,
          do:
            (
              Process.sleep(30)
              Task.async(fn -> :timer.tc(fn -> say(%{"events" => [%{"name" => "Ana", "n" => n}]}) end) end)
            )

    answers = Task.await_many(asked)
    assert Enum.all?(answers, fn {us, _} -> us < 400_000 end)
    late = for _ <- 1..3, do: say()
    assert (Enum.flat_map(answers, &elem(&1, 1)) ++ List.flatten(late)) |> Enum.map(& &1["id"]) == Enum.to_list(1..40)
    assert gateway |> FakeGateway.heard() |> Enum.flat_map(& &1["events"]) |> Enum.map(& &1["n"]) == Enum.to_list(1..40)
  end

  defp back(gateway) do
    start_supervised!(
      {Bandit, plug: {FakeGateway, gateway.agent}, ip: {127, 0, 0, 1}, port: gateway.port, startup_log: false}
    )

    until("the gateway again", fn -> Process.sleep(90) && say() == [] && FakeGateway.heard(gateway) != [] end)
    hd(FakeGateway.heard(gateway))
  end

  test "ours go on while the gateway restarts, and what happened meanwhile reaches it", %{gateway: gateway} do
    own()
    ThousandIsland.stop(gateway.server)
    say(%{"events" => [%{"name" => "Ana", "n" => 1}], "calls" => [%{"op" => "party", "id" => 9}]})
    order = Task.async(fn -> Link.order("tell") end)
    until("our order", fn -> match?([%{op: "tell"}], say()) end)
    say(%{"events" => [%{"name" => "Ana", "n" => 2}]})
    assert %{"events" => [%{"n" => 1}, %{"n" => 2}], "calls" => [%{"op" => "party"}]} = back(gateway)
    Task.shutdown(order)
  end

  test "without a gateway for long, callers hear about it and old news is forgotten", %{gateway: gateway} do
    ThousandIsland.stop(gateway.server)
    say(%{"events" => [%{"name" => "Ana", "n" => 1}], "calls" => [%{"op" => "party", "id" => 9}], "gone" => [5]})

    until("the excuse", 9_000, fn ->
      Process.sleep(90) && Enum.any?(say(), &(&1.op == "tell" and &1.args[:text] =~ "fora do ar"))
    end)

    assert %{"events" => [], "gone" => [5]} = packet = back(gateway)
    refute packet["calls"]
  end

  test "an answer to a gateway that is gone does not reach the new one", %{gateway: gateway} do
    FakeGateway.answer(gateway, "bridge", fn _ -> %{commands: [%{id: 1, op: "old", args: %{}}]} end)
    say()
    FakeGateway.answer(gateway, "bridge", fn _ -> %{commands: [%{id: 1, op: "new", args: %{}}], hello: true} end)
    assert [%{"op" => "new"}] = say()
    FakeGateway.answer(gateway, "bridge", fn _ -> %{commands: []} end)
    say(%{"results" => [%{"id" => 1, "data" => "old"}]})
    say(%{"results" => [%{"id" => 1, "data" => "new"}]})
    assert gateway |> FakeGateway.heard() |> Enum.flat_map(& &1["results"]) == [%{"id" => 1, "data" => "new"}]
    # The world is not told: it would pass for a restart of its own.
    refute Enum.any?(FakeGateway.heard(gateway), & &1["hello"])
  end

  test "a restart of the world ends the orders for the old one", %{gateway: gateway} do
    own()
    say()
    order = Task.async(fn -> Link.order("where") end)
    until("the order", fn -> say() != [] end)
    say(%{"hello" => true})
    assert Task.await(order) == {:error, "the game world restarted"}
    assert_received :offline
    assert List.last(FakeGateway.heard(gateway))["hello"]
  end

  test "an order for the world before its restart does not reach the new one", %{gateway: gateway} do
    FakeGateway.answer(gateway, "bridge", fn packet ->
      unless packet["hello"], do: Process.sleep(400)
      %{commands: if(packet["hello"], do: [], else: [%{id: 1, op: "old", args: %{}}])}
    end)

    assert say() == []
    assert say(%{"hello" => true}) == []
    Process.sleep(200)
    FakeGateway.answer(gateway, "bridge", fn _ -> %{commands: []} end)
    assert say() == []
  end

  test "an answer that never came does not swallow one of the new gateway", %{gateway: gateway} do
    FakeGateway.answer(gateway, "bridge", fn _ -> %{commands: [%{id: 1, op: "old", args: %{}}]} end)
    say()
    FakeGateway.answer(gateway, "bridge", fn _ -> %{commands: [], hello: true} end)
    say()
    FakeGateway.answer(gateway, "bridge", fn _ -> %{commands: []} end)
    send(Link, {:forget, MapSet.new([1])})
    say(%{"results" => [%{"id" => 1, "data" => "new"}]})
    assert List.last(FakeGateway.heard(gateway))["results"] == [%{"id" => 1, "data" => "new"}]
  end

  test "the door: only the world has the key" do
    post = fn body -> Agents.Router.call(conn(:post, "/bridge", body), key: Agents.Secret.new("k")) end
    assert %{status: 200, resp_body: ~s({"commands":[]})} = post.(JSON.encode!(packet()))
    assert post.(JSON.encode!(%{key: "x"})).status == 403
    assert post.("{").status == 400
    assert Agents.Router.call(conn(:get, "/bridge"), key: Agents.Secret.new("k")).status == 404
  end
end
