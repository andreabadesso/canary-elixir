defmodule Agents.Mcp.ToolsTest do
  use Agents.McpCase

  @ladder {104, 104, 7}

  # An answer of the world that moves the character, too.
  defp takes_to(world, op, {x, y, z}) do
    FakeWorld.answers(world, op, fn _ ->
      spawn(fn -> FakeWorld.change(world, "Bia", &%{&1 | "pos" => %{"x" => x, "y" => y, "z" => z}}) end)
      true
    end)
  end

  defp put(world, changes), do: FakeWorld.change(world, "Bia", &Map.merge(&1, changes))
  defp last(world, op), do: List.last(FakeWorld.did(world, op))["args"]

  test "every tool that is offered is used in a test" do
    offered = for tool <- Agents.Mcp.Tools.for(%{pinned: nil}), do: tool.name
    tests = Path.wildcard(Path.join(__DIR__, "*_test.exs")) |> Enum.map_join(&File.read!/1)
    used = ~r/(?:use_tool|meanwhile)\("(\w+)"/ |> Regex.scan(tests) |> Enum.map(&List.last/1)
    assert offered -- used == []
  end

  describe "being somebody" do
    test "list, create, enter, leave", %{world: world} do
      assert [%{"name" => "Ana Clara", "level" => 8, "vocation" => "knight", "inWorld" => false, "routines" => []}, _] =
               use_tool("list_characters", %{}, token: "token-of-ana")

      caio = [token: "token-of-caio"]
      assert {:error, "you have no character yet: call create_character"} = use_tool("enter_world", %{}, caio)
      new = %{name: "Caio", vocation: "monk", sex: "male"}
      assert {:error, "that name is taken"} = use_tool("create_character", %{new | name: "Bia"}, caio)

      assert %{"created" => "Caio", "level" => 8, "vocation" => "monk", "next" => "enter_world"} =
               use_tool("create_character", new, caio)

      assert %{"you" => %{"name" => "Caio"}} = use_tool("enter_world", %{}, caio)
      assert [%{"name" => "Caio", "inWorld" => true}] = use_tool("list_characters", %{}, caio)
      assert %{"left" => "Caio"} = use_tool("leave_world", %{}, caio)
      assert FakeWorld.body(world, "Caio") == nil
    end

    test "one of several has to be chosen, and stays the one meant" do
      ana = [token: "token-of-ana"]
      assert {:error, "no character selected: call enter_world first"} = use_tool("look_around", %{}, ana)
      assert {:error, "choose one of your characters: Ana Clara, Ana Velha"} = use_tool("enter_world", %{}, ana)
      assert %{"you" => %{"name" => "Ana Velha"}} = use_tool("enter_world", %{character: "ana velha"}, ana)
      assert %{"you" => %{"name" => "Ana Clara"}} = use_tool("enter_world", %{character: "Ana Clara"}, ana)
      assert %{"you" => %{"name" => "Ana Clara"}} = use_tool("look_around", %{}, ana)
      # The address decides when it names one.
      assert %{"you" => %{"name" => "Ana Velha"}} =
               use_tool("look_around", %{}, ana ++ [query: "?character=Ana%20Velha"])
    end

    test "the world may refuse", %{world: world} do
      FakeWorld.answers(world, "spawn", fn _ -> {:error, "you are banned"} end)
      assert use_tool("enter_world") == {:error, "you are banned"}
      refute Agents.Mcp.Soul.wanted?("Bia")
    end
  end

  describe "notes" do
    setup :enter

    test "are kept, replaced, deleted and shown on the way in" do
      assert use_tool("read_notes") == []
      assert use_tool("write_note", %{topic: "goal", body: "level 20"}) == %{"saved" => "goal"}
      use_tool("write_note", %{topic: "goal", body: "level 30"})
      assert use_tool("read_notes") == [%{"topic" => "goal", "body" => "level 30"}]
      assert %{"notes" => [%{"topic" => "goal"}]} = use_tool("enter_world")
      use_tool("write_note", %{topic: "goal", body: ""})
      assert use_tool("read_notes") == []
    end
  end

  describe "seeing" do
    setup :enter

    @tag creatures: [
           %{"id" => 7, "kind" => "monster", "name" => "Rat", "x" => 103, "y" => 100, "z" => 7, "hp" => 80},
           %{"id" => 800, "kind" => "npc", "name" => "Xodet", "x" => 96, "y" => 100, "z" => 7}
         ]
    test "look_around", %{world: world} do
      thing = %{"id" => 3264, "name" => "sword", "count" => 1, "x" => 101, "y" => 101, "pickup" => true}
      FakeWorld.answers(world, "scan", fn _ -> %{"items" => [thing, %{thing | "pickup" => false}]} end)
      seen = use_tool("look_around")

      assert %{
               "name" => "Bia",
               "level" => 8,
               "health" => "245/245",
               "mana" => "450/450",
               "gold" => 500,
               "position" => %{"x" => 100, "y" => 100, "z" => 7}
             } = seen["you"]

      assert [
               %{"id" => 7, "distance" => 3, "healthPercent" => 80, "exp" => 15, "maxHealth" => 20},
               %{"name" => "Xodet"} = npc
             ] = seen["creatures"]

      refute Map.has_key?(npc, "exp")
      assert seen["items"] == [%{"id" => 3264, "name" => "sword", "at" => %{"x" => 101, "y" => 101, "z" => 7}}]

      assert %{
               "kind" => "ladder",
               "at" => %{"x" => 104, "y" => 104, "z" => 7},
               "leadsTo" => %{"x" => 104, "y" => 105, "z" => 6}
             } in seen["exits"]

      assert %{
               "kind" => "stairs up",
               "at" => %{"x" => 106, "y" => 104, "z" => 7},
               "leadsTo" => %{"x" => 106, "y" => 104, "z" => 6}
             } in seen["exits"]

      assert length(seen["map"]) == 13
      assert Enum.at(seen["map"], 6) == "....N...@..M....."
      assert Enum.at(seen["map"], 10) == "............<.<.<"
      refute use_tool("look_around", %{map: false})["map"]
    end

    test "character_sheet", %{world: world} do
      FakeWorld.answers(world, "skills", fn _ -> %{"sword" => 30} end)

      spells =
        for {name, level} <- [{"Light", 8}, {"Later", 17}, {"House Kick", 1}],
            do: %{"name" => name, "words" => "x", "level" => level}

      FakeWorld.answers(world, "spells", fn _ -> spells end)
      FakeWorld.answers(world, "quests", fn _ -> [%{"name" => "The Tibia Tales"}] end)
      sheet = use_tool("character_sheet")

      assert %{
               "name" => "Bia",
               "sword" => 30,
               "spells" => [%{"name" => "Light"}],
               "session" => %{"deaths" => 0, "experienceGained" => 0}
             } = sheet

      assert %{"eat" => true, "retaliate" => true, "heal" => [_ | _]} = sheet["reflexes"]
      refute sheet["quests"]
      assert %{"quests" => [%{"name" => "The Tibia Tales"}]} = use_tool("character_sheet", %{quests: true})
    end

    test "inventory", %{world: world} do
      put(world, %{"bag" => %{266 => 3}})

      assert %{"equipment" => %{"backpack" => %{"items" => [%{"id" => 266, "count" => 3}]}}, "openWindows" => []} =
               use_tool("inventory")
    end

    @tag creatures: [%{"id" => 7, "kind" => "monster", "name" => "Rat", "x" => 103, "y" => 100, "z" => 7, "hp" => 80}]
    test "examine", %{world: world} do
      FakeWorld.answers(world, "look", fn _ -> spawn(fn -> text(world, 22, "You see a rat.") end) && true end)
      assert use_tool("examine", %{creature: "rat"}) == %{"description" => "You see a rat."}
      assert last(world, "look") == %{"target" => %{"creature" => 7}}
      use_tool("examine", %{x: 101, y: 100, z: 7})
      assert last(world, "look") == %{"target" => %{"x" => 101, "y" => 100, "z" => 7}}
      put(world, %{"bag" => %{3264 => 1}})
      use_tool("examine", %{item: "sword"})
      assert last(world, "look") == %{"target" => %{"id" => 3264}}
      assert {:error, "say what to look at" <> _} = use_tool("examine")
      assert {:error, ~s(you do not carry "meat")} = use_tool("examine", %{item: "meat"})
    end
  end

  describe "moving" do
    setup :enter

    @tag creatures: [
           %{"id" => 800, "kind" => "npc", "name" => "Xodet", "x" => 96, "y" => 100, "z" => 7},
           %{
             "id" => 900,
             "kind" => "player",
             "name" => "Ana",
             "level" => 9,
             "vocation" => "Druid",
             "x" => 105,
             "y" => 100,
             "z" => 7
           }
         ]
    test "walk_to a place, a town, an NPC and a creature", %{world: world} do
      assert %{
               "arrived" => true,
               "steps" => 4,
               "boats" => [],
               "position" => %{"x" => 100, "y" => 104, "z" => 7},
               "health" => "245/245",
               "where" => _
             } =
               use_tool("walk_to", %{x: 100, y: 104, z: 7})

      assert %{"arrived" => true} = use_tool("walk_to", %{npc: "xodet"})
      assert Agents.Spot.distance(at(world), {96, 100, 7}) == 2
      assert %{"arrived" => true} = use_tool("walk_to", %{creature: "Ana"})
      assert Agents.Spot.distance(at(world), {105, 100, 7}) == 1
      assert %{"arrived" => true} = use_tool("walk_to", %{town: "thais", reach: 0})
      assert at(world) == {100, 100, 7}
    end

    test "walk_to says why it cannot" do
      assert {:error, "unknown town; the towns are Thais"} = use_tool("walk_to", %{town: "Atlantis"})
      assert {:error, "say where to go" <> _} = use_tool("walk_to", %{x: 1})
      assert {:error, "there is no known way to 101,101,3" <> _} = use_tool("walk_to", %{x: 101, y: 101, z: 3})

      assert {:error, ~s(nobody called "Ghost" has a known place; try find_place)} =
               use_tool("walk_to", %{npc: "Ghost"})

      assert {:error, ~s(you do not see "Ghost" here)} = use_tool("walk_to", %{creature: "Ghost"})
    end

    test "walk_to finds a friend of the party out of sight", %{world: world} do
      friend = %{"name" => "Ana", "pos" => %{"x" => 115, "y" => 100, "z" => 7}}
      FakeWorld.answers(world, "party", fn _ -> %{"members" => [friend]} end)
      FakeWorld.change(world, &%{&1 | creatures: [FakeWorld.person("Ana", {115, 100})]})
      assert %{"arrived" => true} = use_tool("walk_to", %{creature: "Ana"})
      assert Agents.Spot.distance(at(world), {115, 100, 7}) == 1
    end

    @tag creatures: [
           %{
             "id" => 900,
             "kind" => "player",
             "name" => "Ana",
             "level" => 9,
             "vocation" => "Druid",
             "x" => 105,
             "y" => 100,
             "z" => 7
           }
         ]
    test "follow takes turns with a walk", %{world: world} do
      # Whoever walks looks before every step whether it may go on.
      walks = fn owner ->
        test = self()

        walk =
          Task.async(fn ->
            :ok = Agents.Mcp.Soul.take_turn("Bia", owner)
            send(test, :walking)
            until("the end of the turn", 5_000, fn -> not Agents.Mcp.Soul.turn?("Bia") end)
            Agents.Mcp.Soul.end_turn("Bia")
          end)

        assert_receive :walking, 1_000
        walk
      end

      routine = %{name: "Bia", owner: "routine knight#1", signal: Agents.Mcp.Signal.new(), until: :infinity}
      follow = fn -> Agents.Mcp.Tools.act("follow").act.(routine, %{creature: 900}) end

      # A routine waits for the agent, however often it asks.
      walk = walks.("agent")
      for _ <- 1..3, do: assert([following: nil, waiting: "agent is walking" <> _] = follow.())
      assert FakeWorld.did(world, "follow") == []
      assert Agents.Mcp.Soul.walker("Bia") == "agent"
      # The agent's own next order ends its walk.
      assert %{"following" => "Ana"} = use_tool("follow", %{creature: 900})
      Task.await(walk)
      assert Agents.Mcp.Soul.walker("Bia") == nil
      assert [following: "Ana"] = follow.()

      walk = walks.("routine knight#1")
      assert {:error, "routine knight#1 is walking the character" <> _} = use_tool("follow", %{creature: 900})
      use_tool("stop")
      Task.await(walk)
    end

    @tag creatures: [
           %{
             "id" => 900,
             "kind" => "player",
             "name" => "Ana",
             "level" => 9,
             "vocation" => "Druid",
             "x" => 105,
             "y" => 100,
             "z" => 7
           }
         ]
    test "follow and stop", %{world: world} do
      assert %{"following" => "Ana"} = use_tool("follow", %{creature: 900})
      assert last(world, "follow")["creature"] == 900
      assert %{"stopped" => true} = use_tool("stop")
      assert FakeWorld.did(world, "stop") != []
    end
  end

  describe "talking" do
    setup :enter

    test "say", %{world: world} do
      assert %{"said" => "oi"} = use_tool("say", %{text: "oi"})
      assert %{"text" => "oi", "mode" => "say"} = last(world, "say")
      use_tool("say", %{text: "oi", mode: "private", to: "Ana"})
      assert %{"mode" => "private", "to" => "Ana"} = last(world, "say")
      use_tool("say", %{text: "oi", mode: "channel", channel: 3})
      assert %{"mode" => "channel", "channel" => 3} = last(world, "say")
      assert {:error, "a private message needs a receiver"} = use_tool("say", %{text: "oi", mode: "private"})
    end

    @tag creatures: [%{"id" => 800, "kind" => "npc", "name" => "Xodet", "x" => 96, "y" => 100, "z" => 7}]
    test "talk_to_npc", %{world: world} do
      assert %{"npc" => "Xodet", "gold" => 500, "bank" => 0, "conversation" => talk} =
               use_tool("talk_to_npc", %{npc: "xodet", lines: ["mission"]})

      assert [%{"you" => "hi", "replies" => ["Hello."]}, %{"you" => "mission", "replies" => ["Hello."]}] = talk
      assert Agents.Spot.distance(at(world), {96, 100, 7}) <= 3

      assert %{"conversation" => [%{"you" => "yes"}]} =
               use_tool("talk_to_npc", %{npc: "xodet", lines: ["yes"], greet: false})

      assert %{"conversation" => [%{"you" => "Hi"}]} = use_tool("talk_to_npc", %{npc: "xodet", lines: ["Hi"]})
    end

    @tag creatures: [
           %{"id" => 801, "kind" => "npc", "name" => "Galuna", "x" => 112, "y" => 120, "z" => 7},
           %{"id" => 802, "kind" => "npc", "name" => "Luna", "x" => 118, "y" => 126, "z" => 7}
         ]
    test "talk_to_npc goes to the one of that name, past somebody whose name has it in it", %{world: world} do
      assert [%{"name" => "Luna"}, %{"name" => "Galuna"}] = use_tool("find_place", %{query: "luna"})["npcs"]
      assert %{"npc" => "Luna"} = use_tool("talk_to_npc", %{npc: "luna", lines: ["trade"]})
      assert Agents.Spot.distance(at(world), {118, 126, 7}) <= 3
      # Part of a name will do where nobody has it for a whole one.
      assert %{"npc" => "Galuna"} = use_tool("talk_to_npc", %{npc: "galu", lines: ["trade"]})
      assert Agents.Spot.distance(at(world), {112, 120, 7}) <= 3
      # Beside her, too, the other one is meant.
      assert %{"npc" => "Luna"} = use_tool("talk_to_npc", %{npc: "Luna", lines: ["trade"]})
      assert Agents.Spot.distance(at(world), {118, 126, 7}) <= 3
    end

    test "tell_owner and think_aloud", %{world: world} do
      FakeWorld.answers(world, "tellOwner", fn _ -> %{"delivered" => true} end)
      assert use_tool("tell_owner", %{text: "all is well"}) == %{"sent" => true, "watchingNow" => true}
      assert last(world, "tellOwner") == %{"text" => "all is well"}
      assert use_tool("think_aloud", %{text: "hm"}) == %{"shown" => true}
      assert last(world, "think") == %{"text" => "hm"}
      assert ["You told your owner: all is well", "hm"] = for(%{"text" => text} <- use_tool("recent_events"), do: text)
    end
  end

  describe "fighting" do
    setup :enter

    @tag creatures: [%{"id" => 7, "kind" => "monster", "name" => "Rat", "x" => 101, "y" => 100, "z" => 7, "hp" => 20}]
    test "attack until it is dead", %{world: world} do
      assert %{
               "target" => "Rat",
               "killed" => true,
               "experience" => 15,
               "loot" => ["Loot of a rat: nothing."],
               "health" => "245/245"
             } = use_tool("attack")

      assert %{"session" => %{"kills" => %{"rat" => 1}, "experienceGained" => 15}} = use_tool("character_sheet")
      assert {:error, "there is no monster in view"} = use_tool("attack")
      assert last(world, "attack")["creature"] == 7
    end

    @tag creatures: [
           %{"id" => 7, "kind" => "monster", "name" => "Rat", "x" => 101, "y" => 100, "z" => 7, "hp" => 10_000}
         ]
    test "attack without waiting, or not for long" do
      assert %{"attacking" => "Rat"} = use_tool("attack", %{target: "rat", until_dead: false})
      assert %{"killed" => false, "healthPercent" => left} = use_tool("attack", %{target: 7, timeout: 1})
      assert left < 10_000
    end

    test "cast and fight_mode", %{world: world} do
      assert %{"cast" => "exori", "mana" => "450/450"} = use_tool("cast", %{words: "exori", turn: "south"})
      assert last(world, "turn") == %{"dir" => 2}
      assert %{"text" => "exori"} = last(world, "say")

      assert %{"stance" => "defense", "chase" => false, "secure" => true} =
               use_tool("fight_mode", %{stance: "defense", chase: false})

      assert last(world, "modes") == %{"fight" => 3, "chase" => false, "secure" => true}
    end

    @tag creatures: [%{"id" => 7, "kind" => "monster", "name" => "Rat", "x" => 101, "y" => 100, "z" => 7, "hp" => 100}]
    test "set_reflexes changes what it does by itself", %{world: world} do
      usual = use_tool("character_sheet")["reflexes"]
      changed = use_tool("set_reflexes", %{retaliate: false, heal: [%{below: 90, item: "health potion"}]})
      assert %{"retaliate" => false, "eat" => true, "heal" => [%{"below" => 90, "item" => 266} = rule]} = changed
      refute Map.has_key?(rule, "spell")
      assert changed["mana"] == usual["mana"]

      put(world, %{"bag" => %{266 => 5}, "hp" => 200})
      until("the potion", fn -> Enum.any?(FakeWorld.did(world, "useOn"), &(&1["args"]["item"]["id"] == 266)) end)
      text(world, 24, "You lose 5 hitpoints due to an attack by a rat.")
      Process.sleep(300)
      assert FakeWorld.did(world, "attack") == []

      assert use_tool("set_reflexes", %{reset: true}) == usual
    end
  end

  describe "things" do
    setup :enter

    test "use_item: what it carries, on itself, on others, from windows", %{world: world} do
      put(world, %{"bag" => %{266 => 5, 3577 => 1}})
      assert %{"used" => true, "openWindows" => [], "position" => _} = use_tool("use_item", %{item: "meat"})
      assert last(world, "use") == %{"item" => %{"id" => 3577}}
      # Potions are for drinking unless somebody says otherwise.
      use_tool("use_item", %{item: "health potion"})
      assert last(world, "useOn") == %{"item" => %{"id" => 266}, "target" => %{"self" => true}}
      FakeWorld.change(world, &%{&1 | creatures: [FakeWorld.person("Ana", {101, 100})]})
      until("Ana", fn -> Agents.Body.state("Bia")["creatures"] != [] end)
      use_tool("use_item", %{item: 266, on: "Ana"})
      assert last(world, "useOn")["target"] == %{"creature" => 900}
      use_tool("use_item", %{window: 1, index: 2})
      assert last(world, "use") == %{"item" => %{"window" => 1, "index" => 2}}
      assert {:error, ~s(you do not carry "sword")} = use_tool("use_item", %{item: "sword"})
      assert {:error, _} = use_tool("use_item")
    end

    test "use_item: something on the map, next to it", %{world: world} do
      assert %{"used" => true} = use_tool("use_item", %{x: 105, y: 100, z: 7})
      assert Agents.Spot.distance(at(world), {105, 100, 7}) == 1
      assert last(world, "use") == %{"item" => %{"x" => 105, "y" => 100, "z" => 7}}
    end

    test "use_item climbs", %{world: world} do
      {x, y, z} = @ladder
      takes_to(world, "use", {104, 105, 6})

      assert %{"used" => true, "changedFloor" => true, "position" => %{"z" => 6}} =
               use_tool("use_item", %{x: x, y: y, z: z})
    end

    test "use_item knows what a way needs" do
      assert {:error, "those are stairs or a hole" <> _} = use_tool("use_item", %{x: 106, y: 104, z: 7})
      assert {:error, "that spot needs a rope" <> _} = use_tool("use_item", %{x: 108, y: 104, z: 7})
    end

    test "move_item", %{world: world} do
      put(world, %{"bag" => %{3264 => 1}})

      assert %{"moved" => true, "freeCapacity" => 400} =
               use_tool("move_item", %{item: "sword", to_x: 101, to_y: 100, to_z: 7, count: 1})

      assert last(world, "move") == %{
               "item" => %{"id" => 3264},
               "to" => %{"x" => 101, "y" => 100, "z" => 7},
               "count" => 1
             }

      use_tool("move_item", %{slot: "ring", to_window: 2})
      assert last(world, "move") == %{"item" => %{"slot" => "ring"}, "to" => %{"window" => 2}}
      assert {:error, "the item stayed where it was" <> _} = use_tool("move_item", %{item: "sword", to_slot: "head"})
      assert {:error, "say where to: " <> _} = use_tool("move_item", %{item: "sword"})
      assert {:error, "say which item to move"} = use_tool("move_item", %{to_slot: "bag"})
    end

    test "loot_corpse", %{world: world} do
      FakeWorld.answers(world, "loot", fn _ ->
        spawn(fn -> text(world, 19, "You looted 3 gold.") end) && %{"taken" => 1}
      end)

      assert %{"taken" => 1, "heard" => ["You looted 3 gold."]} = use_tool("loot_corpse", %{x: 104, y: 100, z: 7})
      assert Agents.Spot.distance(at(world), {104, 100, 7}) == 1
      assert last(world, "loot") == %{"x" => 104, "y" => 100, "z" => 7}
    end
  end

  describe "trading" do
    setup :enter

    @tag creatures: [%{"id" => 800, "kind" => "npc", "name" => "Xodet", "x" => 96, "y" => 100, "z" => 7}]
    test "shop", %{world: world} do
      assert %{"npc" => "Xodet", "offers" => offers, "gold" => 500} = use_tool("shop", %{npc: "xodet"})

      assert [
               %{"item" => "arrow"},
               %{"item" => "health potion", "id" => 266, "costs" => 50},
               %{"item" => "meat"},
               %{"item" => "sword", "pays" => 25} = sword
             ] = offers

      refute Map.has_key?(sword, "costs")
      assert %{"offers" => [%{"item" => "meat"}]} = use_tool("shop", %{npc: "xodet", filter: "MEAT"})

      put(world, %{"bag" => %{3264 => 2}})

      deals = %{
        npc: "xodet",
        sell: [%{item: "sword"}, %{item: "meat"}],
        buy: [%{item: "health potion", count: 3}, %{item: "dragon"}]
      }

      assert %{"report" => report, "balance" => -100, "gold" => 400} = use_tool("shop", deals)

      assert report == [
               "sold 2 sword for 50 gold",
               "Xodet does not buy meat",
               "bought 3 health potion for 150 gold",
               "Xodet does not sell dragon"
             ]

      FakeWorld.answers(world, "buy", fn _ -> true end)

      assert %{"report" => ["no meat arrived: " <> _]} =
               use_tool("shop", %{npc: "xodet", buy: [%{item: "meat", count: 2}]})
    end

    @tag creatures: [%{"id" => 801, "kind" => "npc", "name" => "Naji", "x" => 103, "y" => 98, "z" => 7}]
    test "bank", %{world: world} do
      words = fn -> for %{"mode" => "npc", "text" => text} <- FakeWorld.said(world), do: text end

      assert %{"npc" => "Naji", "gold" => 500, "bank" => 0, "conversation" => [%{"you" => "hi"}, %{"you" => "balance"}]} =
               use_tool("bank", %{action: "balance"})

      use_tool("bank", %{action: "deposit_all"})
      assert ["hi", "deposit all", "yes"] = Enum.take(words.(), -3)
      use_tool("bank", %{action: "withdraw", amount: 20})
      assert ["hi", "withdraw 20", "yes"] = Enum.take(words.(), -3)
      use_tool("bank", %{action: "transfer", amount: 20, to: "Ana"})
      assert ["hi", "transfer 20 to Ana", "yes"] = Enum.take(words.(), -3)
      assert {:error, "say how much"} = use_tool("bank", %{action: "withdraw"})
      assert {:error, "say who receives the transfer"} = use_tool("bank", %{action: "transfer", amount: 20})
    end

    @tag creatures: [
           %{
             "id" => 900,
             "kind" => "player",
             "name" => "Ana",
             "level" => 9,
             "vocation" => "Druid",
             "x" => 104,
             "y" => 100,
             "z" => 7
           }
         ]
    test "trade_with_player and answer_trade", %{world: world} do
      put(world, %{"bag" => %{3264 => 1}})
      assert %{"trade" => "waiting for their offer"} = use_tool("trade_with_player", %{player: "Ana", item: "sword"})
      assert last(world, "trade") == %{"item" => %{"id" => 3264}, "partner" => 900}
      assert Agents.Spot.distance(at(world), {104, 100, 7}) == 1
      FakeWorld.happens(world, "Bia", %{"kind" => "trade", "type" => 2, "author" => "Ana", "text" => "a bag"})
      until("the offer", fn -> Agents.Mcp.Soul.read("Bia", & &1.trade) end)
      assert %{"trade" => %{"partner" => "Ana", "receives" => ["a bag"]}} = use_tool("answer_trade", %{accept: true})
      assert FakeWorld.did(world, "acceptTrade") != []
      use_tool("answer_trade", %{accept: false})
      assert FakeWorld.did(world, "closeTrade") != []
    end
  end

  describe "people" do
    setup :enter

    @tag creatures: [
           %{
             "id" => 900,
             "kind" => "player",
             "name" => "Ana",
             "level" => 9,
             "vocation" => "Druid",
             "x" => 104,
             "y" => 100,
             "z" => 7
           }
         ]
    test "party", %{world: world} do
      FakeWorld.answers(world, "party", fn _ -> %{"inParty" => false} end)
      assert %{"inParty" => false} = use_tool("party")
      use_tool("party", %{action: "invite", player: "Ana"})

      assert %{"action" => "invite", "active" => true, "target" => 900} in Enum.map(
               FakeWorld.did(world, "party"),
               & &1["args"]
             )

      use_tool("party", %{action: "share"})
      assert %{"action" => "share", "active" => true} in Enum.map(FakeWorld.did(world, "party"), & &1["args"])
      assert {:error, "say which player"} = use_tool("party", %{action: "join"})
    end

    test "who_is_online", %{world: world} do
      online = [%{"name" => "Ana", "level" => 9, "agent" => true}]
      FakeWorld.answers(world, "online", fn _ -> online end)
      answer = use_tool("who_is_online")
      assert (is_map(answer) && answer["result"]) || answer == online
    end

    test "answer_window", %{world: world} do
      assert {:error, "no dialog window is open"} = use_tool("answer_window", %{button: 1})

      FakeWorld.happens(world, "Bia", %{
        "kind" => "modal",
        "type" => 77,
        "author" => "Reward",
        "text" => "Choose",
        "extra" => %{"button:1" => "Ok"}
      })

      until("the window", fn -> Agents.Mcp.Soul.read("Bia", & &1.modal) end)
      assert %{"answered" => "Reward"} = use_tool("answer_window", %{button: 1})
      assert last(world, "modal") == %{"window" => 77, "button" => 1}
      assert {:error, _} = use_tool("answer_window", %{button: 1})
    end
  end

  describe "a party for hire" do
    setup :enter
    @describetag :capture_log

    test "is refused where there is none" do
      assert {:error, "companions are not available here"} = use_tool("complete_party")
      assert {:error, "companions are not available here"} = use_tool("party_hunt")
    end

    @tag parties: []
    test "complete_party calls those who are missing, tells of them and sends them home", %{world: world} do
      assert use_tool("complete_party", %{action: "status"}) == %{"party" => "no companions"}
      assert %{"arrived" => [_, _, _] = names} = use_tool("complete_party")

      assert Enum.sort(for(name <- names, do: name |> String.split(" (") |> List.last())) == [
               "druid)",
               "paladin)",
               "sorcerer)"
             ]

      names = for name <- names, do: name |> String.split(" (") |> hd()
      for name <- names, do: assert(FakeWorld.body(world, name))
      assert use_tool("complete_party") == %{"arrived" => []}

      assert %{"leader" => "Bia", "level" => 8, "members" => members, "deaths" => 0} =
               report = use_tool("complete_party", %{action: "status"})

      assert Enum.sort(for(%{"role" => role} <- members, do: role)) == ["druid", "mage", "paladin"]
      refute report["autopilot"]
      assert use_tool("complete_party", %{action: "dismiss"}) == %{"dismissed" => true}
      assert use_tool("complete_party", %{action: "dismiss"}) == %{"dismissed" => false}
      for name <- names, do: assert(FakeWorld.body(world, name) == nil)
    end

    @tag parties: []
    test "party_hunt plays the character around a place until it is stopped", %{world: world} do
      assert {:error, "complete the party first: nobody hunts alone on autopilot"} =
               use_tool("party_hunt", %{action: "start"})

      assert use_tool("party_hunt") == %{"party" => "no companions"}
      use_tool("complete_party")
      place = %{x: 118, y: 104, z: 7}
      nowhere = %{action: "start", at: %{x: 92, y: 126, z: 7}, radius: 6}
      assert {:error, "no monsters live within reach of that place on that floor"} = use_tool("party_hunt", nowhere)

      assert %{"hunting" => %{"Rat" => _}, "around" => %{"x" => 118, "y" => 104, "z" => 7}, "untilLevel" => 18} =
               use_tool("party_hunt", %{action: "start", at: place})

      until("on the way there", fn -> elem(at(world), 0) > 104 end)

      assert %{
               "autopilot" => %{
                 "untilLevel" => 18,
                 "levelsGained" => 0,
                 "experiencePerHour" => _,
                 "around" => %{"x" => 118}
               }
             } = use_tool("party_hunt")

      refute use_tool("party_hunt", %{action: "stop"})["autopilot"]
    end

    @tag parties: []
    test "a death ends the hunt, the agent hears of it, and the character comes back", %{world: world} do
      use_tool("complete_party")
      use_tool("party_hunt", %{action: "start", at: %{x: 118, y: 104, z: 7}, until_level: 30})
      wait = meanwhile("wait_for_events", %{seconds: 30, types: ["routine_ended"]})
      Process.sleep(300)
      FakeWorld.die(world, "Bia")
      assert %{"events" => events} = Task.await(wait, 20_000)
      assert "died" in for(%{"type" => type} <- events, do: type)
      until("she is back", fn -> FakeWorld.body(world, "Bia") != nil end)
      told = fn -> for %{"text" => text} <- use_tool("recent_events"), do: text end
      until("why it stopped", fn -> "The hunt on autopilot stopped: you died at level 8." in told.() end)
      refute use_tool("party_hunt")["autopilot"]
    end
  end

  describe "knowledge" do
    setup :enter

    test "find_place" do
      assert %{
               "towns" => [],
               "npcs" => [%{"name" => "Xodet", "at" => %{"x" => 96}, "distance" => 4, "sells" => sells}],
               "monsters" => []
             } = use_tool("find_place", %{query: "xod"})

      assert length(sells) == 5
      assert %{"npcs" => [%{"name" => "Naji", "role" => "banker"}]} = use_tool("find_place", %{query: "bank"})
      assert %{"towns" => [%{"name" => "Thais", "distance" => 0}]} = use_tool("find_place", %{query: "thais"})

      assert %{"monsters" => [%{"name" => "Rat", "spots" => [%{"spawns" => _, "alsoThere" => _} | _]}]} =
               use_tool("find_place", %{query: "rat"})
    end

    test "plan_route" do
      assert %{
               "possible" => true,
               "steps" => 10,
               "estimatedSeconds" => 4,
               "fares" => 0,
               "yourGold" => 500,
               "tools" => [],
               "boats" => [],
               "questsNeeded" => [],
               "strongestMonstersNearby" => near
             } =
               use_tool("plan_route", %{x: 112, y: 100, z: 7})

      assert %{"name" => "Rat", "exp" => 15, "maxHit" => 8} in near
      assert %{"possible" => true} = use_tool("plan_route", %{npc: "Xodet"})
      assert %{"possible" => false, "reason" => _} = use_tool("plan_route", %{x: 100, y: 100, z: 3})
      assert {:error, "say where to" <> _} = use_tool("plan_route", %{town: "Atlantis"})
    end

    @tag :tmp_dir
    test "read_wiki, with what holds here", %{tmp_dir: directory} do
      atlas = Application.get_env(:canary_agents, :atlas)
      on_exit(fn -> Application.put_env(:canary_agents, :atlas, atlas) end)
      Application.put_env(:canary_agents, :atlas, directory)
      nothing = "the wiki has nothing about that: try other words, in English"
      assert {:error, ^nothing} = use_tool("read_wiki", %{query: "rat"})

      rows = [[1, "Rat", "", "", "Rats live in sewers."], [2, "Health Potion", "", "", "Heals. Rats like it."]]
      Atlas.WikiBaker.bake(rows, [["Rat", 1], ["Health Potion", 2]], [], [], Path.join(directory, "wiki.bin"))

      assert %{"passages" => passages, "onThisServer" => facts, "source" => source} =
               use_tool("read_wiki", %{query: "rats"})

      assert %{"title" => "Rat", "section" => "", "text" => "Rats live in sewers."} in passages

      assert Enum.any?(
               facts,
               &(&1 =~ ~r/\ARat: 20 de vida, 15 de experiência base. .+ Nasce em: no centro de Thais\.\z/)
             )

      assert Enum.any?(facts, &(&1 =~ "health potion: o jogador pode COMPRAR de: Xodet por 50 gold, "))
      assert source =~ "CC BY-SA"

      assert Agents.Facts.in_portuguese("44 tiles east of Rathleton, 1 floor up") ==
               "44 quadrados a leste de Rathleton, 1 andar acima do chão"

      assert Agents.Facts.in_portuguese("9 tiles southwest of Edron, 3 floors underground") ==
               "9 quadrados a sudoeste de Edron, 3 andares abaixo do chão"

      assert length(use_tool("read_wiki", %{query: "rats", limit: 1})["passages"]) == 1
      assert {:error, ^nothing} = use_tool("read_wiki", %{query: "unicorns"})
    end

    test "monster_info and item_info" do
      assert %{
               "name" => "Rat",
               "hp" => 20,
               "exp" => 15,
               "maxHit" => 8,
               "nearest" => [%{"distance" => _} | _],
               "loot" => []
             } = use_tool("monster_info", %{name: "rat"})

      assert %{"name" => "Dragon"} = use_tool("monster_info", %{name: "drag"})
      assert {:error, ~s(no monster is called "Unicorn")} = use_tool("monster_info", %{name: "Unicorn"})

      assert %{
               "id" => 266,
               "name" => "health potion",
               "carried" => 0,
               "soldBy" => [%{"npc" => "Xodet", "price" => 50, "distance" => 4}],
               "boughtBy" => []
             } = use_tool("item_info", %{item: "health potion"})

      assert %{"boughtBy" => [%{"npc" => "Xodet", "price" => 25}]} = use_tool("item_info", %{item: 3264})
      assert {:error, ~s(no item is called "nonsense")} = use_tool("item_info", %{item: "nonsense"})
    end

    test "suggest_hunts" do
      assert %{"level" => 8, "spots" => spots, "hint" => _} = use_tool("suggest_hunts")
      assert is_list(spots)
      for spot <- spots, do: assert(%{"monster" => "Rat", "exp" => 15, "steps" => _, "at" => %{"z" => 7}} = spot)
    end
  end

  describe "attention" do
    setup :enter

    test "wait_for_events wakes for what matters", %{world: world} do
      wait = meanwhile("wait_for_events", %{seconds: 30})
      Process.sleep(200)
      text(world, 24, "You lose 5 hitpoints.")
      Process.sleep(200)
      refute Task.yield(wait, 0)
      FakeWorld.says(world, "Ana", "oi")

      assert %{
               "events" => [%{"type" => "heard", "text" => "Ana says: oi", "seq" => _, "secondsAgo" => 0}],
               "you" => %{"health" => "245/245"},
               "session" => _,
               "routines" => []
             } = Task.await(wait, 5_000)

      # Not told twice.
      refute use_tool("stop")["meanwhile"]
    end

    test "wait_for_events for some kinds, and what always wakes", %{world: world} do
      wait = meanwhile("wait_for_events", %{seconds: 30, types: ["damage_taken"]})
      Process.sleep(200)
      FakeWorld.says(world, "Ana", "oi")
      Process.sleep(400)
      refute Task.yield(wait, 0)
      text(world, 24, "You lose 5 hitpoints.")
      assert %{"events" => [%{"type" => "heard"}, %{"type" => "damage_taken"}]} = Task.await(wait, 5_000)

      wait = meanwhile("wait_for_events", %{seconds: 30, types: ["damage_taken"]})
      FakeWorld.happens(world, "Bia", %{"kind" => "owner", "text" => "hey"})
      assert %{"events" => [%{"type" => "owner_message"}]} = Task.await(wait, 5_000)
      assert %{"events" => []} = use_tool("wait_for_events", %{seconds: 1})
    end

    test "recent_events", %{world: world} do
      for n <- 1..3, do: text(world, 24, "You lose #{n} hitpoints.")
      text(world, 25, "You heal.")
      until("all of it", fn -> length(Agents.Mcp.Soul.read("Bia", & &1.events)) == 4 end)

      assert ["You lose 1 hitpoints.", _, _, "You heal."] =
               for(%{"text" => text} <- use_tool("recent_events"), do: text)

      assert [%{"text" => "You lose 3 hitpoints."}] = use_tool("recent_events", %{limit: 1, types: ["damage_taken"]})
    end
  end
end
