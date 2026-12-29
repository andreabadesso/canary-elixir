defmodule Agents.BodyTest do
  use ExUnit.Case
  import Eventually
  alias Agents.{Body, Guide}

  @name "Zeca Trovao"
  setup_all do: FakeAtlas.share()

  setup do
    gateway = FakeGateway.start(%{"bridge" => fn _ -> %{commands: []} end})
    start_supervised!({Finch, name: Agents.Http})
    start_supervised!({Registry, keys: :unique, name: Agents.Names})
    start_supervised!({Task.Supervisor, name: Agents.Tasks})
    start_supervised!({Guide, []})
    start_supervised!({Agents.Link, key: "k", gateway: gateway.url})
    start_supervised!({Agents.Audience, key: "k", gateway: gateway.url, names: [@name], count: 1})
    start_supervised!({Body, name: @name})
    world = start_supervised!({FakeWorld, friar: FakeWorld.body(@name, 8, "Knight"), creatures: []})
    until("the character", fn -> Body.state(@name) end)
    %{world: world}
  end

  defp hurt(world), do: FakeWorld.change(world, @name, &%{&1 | "hp" => 60, "bag" => %{266 => 5}})
  defp heals(world), do: length(FakeWorld.said(world)) + length(FakeWorld.did(world, "useOn"))

  test "whoever follows hears about everything, once each", %{world: world} do
    assert %{"name" => @name} = Body.follow(@name)
    Body.follow(@name)
    assert_receive {:body, @name, %{"pos" => _, "carried" => _}}
    FakeWorld.says(world, "Bia", "oi zeca")
    assert_receive {:happened, @name, %{type: :heard, from: "Bia", text: "oi zeca", seq: _}}
    refute_receive {:happened, @name, %{type: :heard}}, 100
    FakeWorld.change(world, @name, &%{&1 | "level" => 9})
    assert_receive {:happened, @name, %{type: :level_up}}
    FakeWorld.die(world, @name)
    assert_receive {:happened, @name, %{type: :died}}
    assert_receive {:body, @name, nil}
  end

  test "the world's own words are for those who ask for them", %{world: world} do
    hit = %{"kind" => "text", "type" => 23, "text" => "A rat loses 5 hitpoints."}
    Body.follow(@name)
    FakeWorld.happens(world, @name, hit)
    refute_receive {:told, _, _}, 100
    Body.follow(@name, raw: true)
    FakeWorld.happens(world, @name, hit)
    assert_receive {:told, @name, %{"text" => "A rat loses 5 hitpoints."}}
    refute_receive {:told, _, _}, 50
  end

  test "with a brain in charge the reflexes rest, and come back when it is silent", %{world: world} do
    Body.mind(@name, :brain)
    hurt(world)
    Process.sleep(2_000)
    assert heals(world) == 0
    Body.mind(@name, :brain)
    Process.sleep(1_500)
    assert heals(world) == 0
    until("the reflexes", 3_000, fn -> heals(world) > 0 end)
  end

  test "a brain that dies or gives the character back is replaced at once", %{world: world} do
    test = self()

    brain =
      spawn(fn ->
        Body.follow(@name)
        Body.mind(@name, :brain)
        send(test, :ready)
        Process.sleep(:infinity)
      end)

    assert_receive :ready
    hurt(world)
    Process.sleep(1_300)
    assert heals(world) == 0
    Process.exit(brain, :kill)
    until("the reflexes", 1_200, fn -> heals(world) > 0 end)

    Body.mind(@name, :brain)
    Process.sleep(1_300)
    before = heals(world)
    Body.mind(@name, :reflexes)
    until("the reflexes again", 1_500, fn -> heals(world) > before end)
  end
end
