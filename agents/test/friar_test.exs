defmodule Agents.FriarTest do
  use ExUnit.Case
  import Eventually

  setup_all do: FakeAtlas.share()

  defp field(options \\ [], ask \\ fn _ -> %{answer: %{say: "Vai em paz,\n  Fulano."}} end) do
    gateway = FakeGateway.start(%{"bridge" => fn _ -> %{commands: []} end, "ask" => ask})
    children = Agents.Application.children("k", gateway.url, FakeAccounts)
    start_supervised!(%{id: :service, start: {Supervisor, :start_link, [children, [strategy: :rest_for_one]]}})
    start_supervised!({FakeWorld, options})
  end

  defp person(id, name, price \\ 0),
    do: %{"op" => "bless", "id" => id, "name" => name, "level" => 30, "vocation" => "Knight", "price" => price}

  test "two callers are served in turn, a repeated call counts once, and he goes home" do
    world = field()
    FakeWorld.call(world, person(5, "Fulano"))
    FakeWorld.call(world, person(5, "Fulano"))
    FakeWorld.call(world, person(6, "Beltrano", 9000))
    until("both blessings", 15_000, fn -> length(FakeWorld.did(world, "bless")) == 2 end)

    assert Enum.map(FakeWorld.did(world, "bless"), & &1["args"]) == [
             %{"id" => 77, "player" => 5, "agreed" => 0},
             %{"id" => 77, "player" => 6, "agreed" => 9000}
           ]

    assert FakeWorld.did(world, "follow") != []
    assert FakeWorld.heard?(world, "atende mais 1 antes de você")
    assert FakeWorld.heard?(world, "Fulano! Ouvi o teu chamado.")
    assert FakeWorld.heard?(world, "Vai em paz, Fulano.")
    assert FakeWorld.heard?(world, "7 bênçãos de presente")
    until("the way home", fn -> length(FakeWorld.did(world, "despawn")) == 1 end)
    assert [%{"args" => %{"name" => "Frei Serafim"}}] = FakeWorld.did(world, "spawn")
    assert FakeWorld.heard?(world, "7 bênçãos por 9000 gold")
  end

  test "he waits for a fight to end, and says so once" do
    world = field()
    FakeWorld.refuse(world, ["fighting", "fighting"])
    FakeWorld.call(world, person(5, "Fulano"))
    until("the blessing after the fight", fn -> length(FakeWorld.did(world, "bless")) == 3 end)
    assert Enum.count(FakeWorld.did(world, "say"), &(&1["args"]["text"] =~ "Termina a luta")) == 1
  end

  test "a refusal is said politely, and whoever left is not visited" do
    world = field()
    FakeWorld.refuse(world, ["blessed"])
    FakeWorld.call(world, person(5, "Fulano"))
    until("the goodbye", fn -> FakeWorld.did(world, "despawn") != [] end)
    assert FakeWorld.heard?(world, "já estás abençoado")
    stop_supervised!(FakeWorld)
    stop_supervised!(:service)
    empty = field(online: false)
    FakeWorld.call(empty, person(5, "Fulano"))
    until("a look", fn -> FakeWorld.did(empty, "where") != [] end)
    Process.sleep(200)
    assert FakeWorld.did(empty, "spawn") == []
  end

  for {what, ask} <- [
        failing: quote(do: fn _ -> 500 end),
        silent: quote(do: fn _ -> %{answer: nil} end),
        nonsense: quote(do: fn _ -> "<html>" end),
        numbers: quote(do: fn _ -> %{answer: %{say: 42}} end),
        magic: quote(do: fn _ -> %{answer: %{say: "Utevo  Lux"}} end)
      ] do
    test "there is something kind to say with a model that is #{what}" do
      world = field([], unquote(ask))
      FakeWorld.call(world, person(5, "Fulano"))
      until("the news", fn -> FakeWorld.heard?(world, "7 bênçãos") end)
      assert [_, %{"args" => %{"text" => words}}] = FakeWorld.did(world, "say")
      assert words =~ ~r/^(Que a sabedoria|Que o abraço|Os deuses viram)/
    end
  end

  test "a slow model is not waited for" do
    world = field([], fn _ -> Process.sleep(12_000) end)
    FakeWorld.call(world, person(5, "Fulano"))
    until("the news", 9_000, fn -> FakeWorld.heard?(world, "7 bênçãos") end)
  end

  test "found in the world with nobody to visit, he goes home; hurt, he heals himself" do
    world = field(friar: %{FakeWorld.friar("Frei Serafim") | "hp" => 90})
    until("the spell", fn -> Enum.any?(FakeWorld.did(world, "say"), &(&1["args"]["text"] == "exura gran")) end)
    until("the way home", 12_000, fn -> FakeWorld.did(world, "despawn") != [] end)
  end
end
