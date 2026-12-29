defmodule Agents.Mcp.DiaryTest do
  use ExUnit.Case
  alias Agents.Mcp.Diary

  setup_all do: FakeAtlas.share()

  @me %{
    "id" => 1,
    "name" => "Bia",
    "pos" => %{"x" => 100, "y" => 100, "z" => 7},
    "hp" => 200,
    "maxHp" => 200,
    "exp" => 1000,
    "level" => 8,
    "client" => false,
    "creatures" => []
  }

  defp diary, do: Diary.see(Diary.new(), @me)
  defp hear(diary \\ diary(), event), do: Diary.hear(diary, event)
  defp message(diary \\ diary(), type, text), do: hear(diary, %{"kind" => "text", "type" => type, "text" => text})
  defp told(diary), do: for(event <- Diary.since(diary, 0), do: {event.type, event.text})

  defp player(name, more \\ %{}),
    do:
      Map.merge(
        %{
          "id" => 5,
          "kind" => "player",
          "name" => name,
          "level" => 40,
          "vocation" => "Knight",
          "x" => 102,
          "y" => 100,
          "z" => 7
        },
        more
      )

  test "sorts what the world says" do
    for {type, text, kind, heard} <- [
          {21, "There is no way.", "refused", "There is no way."},
          {21, "You are poisoned.", "condition", "You are poisoned."},
          {22, "You see a sword.", "look", "You see a sword."},
          {23, "A rat loses 5 hitpoints.", "damage_dealt", "A rat loses 5 hitpoints."},
          {24, "You lose 5 hitpoints.", "damage_taken", "You lose 5 hitpoints."},
          {25, "You heal.", "healed", "You heal."},
          {26, "You gained 15 experience points.", "experience", "You gained 15 experience points."},
          {31, "Loot of a rat: {3031|3 gold coins}, cheese.", "loot", "Loot of a rat: 3 gold coins, cheese."},
          {32, "It is a deal.", "trade_info", "It is a deal."},
          {34, "Ana has joined.", "party", "Ana has joined."},
          {19, "Welcome.", "message", "Welcome."}
        ] do
      assert told(message(type, text)) == [{kind, heard}]
    end

    for {type, text} <- [{21, "Message sent to Ana."}, {27, "noise"}, {19, ""}],
        do: assert(told(message(type, text)) == [])
  end

  test "hears people and NPCs, but not itself, monsters or spells" do
    said = %{"kind" => "say", "author" => "Ana", "authorId" => 5, "authorKind" => "player", "type" => 1, "text" => "oi"}
    assert told(hear(said)) == [{"heard", "Ana says: oi"}]
    assert told(hear(%{said | "type" => 2})) == [{"heard", "Ana whispers: oi"}]
    assert told(hear(%{said | "type" => 3})) == [{"heard", "Ana yells: oi"}]
    assert told(hear(%{said | "authorKind" => "npc"})) == [{"npc", "Ana says: oi"}]

    for other <- [%{"authorId" => 1}, %{"authorKind" => "monster"}, %{"text" => "exura"}, %{"type" => 9}],
        do: assert(told(hear(Map.merge(said, other))) == [])

    assert [%{notable: true, from: "Ana", data: [text: "oi"]}] =
             Diary.since(hear(%{"kind" => "private", "author" => "Ana", "text" => "oi"}), 0)

    assert told(hear(%{"kind" => "owner", "text" => "go"})) == [{"owner_message", "Your owner says: go"}]
    channel = %{"kind" => "channel", "author" => "Ana", "channel" => 3, "text" => "oi"}
    assert told(hear(channel)) == [{"channel", "[channel 3] Ana: oi"}]
    assert told(hear(%{channel | "author" => "Bia"})) == []
  end

  test "keeps count of kills and loot" do
    diary =
      diary()
      |> message(31, "Loot of a rat: 3 gold coins, a cheese.")
      |> message(31, "Loot of a rat: nothing.")
      |> message(31, "Loot of the Old Widow: 2 gold coins (extra).")

    diary = Diary.see(diary, %{@me | "exp" => 1300, "level" => 9})
    session = Diary.session(diary)
    assert session[:kills] == %{"rat" => 2, "Old Widow" => 1}
    assert %{"gold coins" => 3, "cheese" => 1} = session[:loot]
    assert {300, 1, 0} = {session[:experienceGained], session[:levelsGained], session[:deaths]}
  end

  test "notices levels, low health, the owner and company, each once" do
    assert told(Diary.see(diary(), %{@me | "level" => 9})) == [{"level_up", "You advanced from level 8 to 9."}]
    assert told(Diary.see(diary(), %{@me | "level" => 7})) == [{"level_down", "You fell from level 8 to 7."}]
    low = %{@me | "hp" => 50}
    assert told(diary() |> Diary.see(low) |> Diary.see(low)) == [{"low_health", "Your health is down to 50/200."}]
    watched = %{@me | "client" => true}
    assert [{"owner_watching", _}, {"owner_left", _}] = told(diary() |> Diary.see(watched) |> Diary.see(@me))
    met = %{@me | "creatures" => [player("Ana")]}

    assert told(diary() |> Diary.see(met) |> Diary.see(met)) == [
             {"player_appeared", "Ana (level 40 Knight) came into view."}
           ]

    # After a jump everybody around is new.
    assert told(Diary.see(diary(), put_in(met["pos"]["x"], 110))) == []
  end

  test "knows who attacks it, unless they are friends" do
    blow = "You lose 20 hitpoints due to an attack by Ana."
    met = fn more -> Diary.see(Diary.new(), %{@me | "creatures" => [player("Ana", more)]}) end

    assert [{"attacked_by_player", "Ana (level 40) is attacking you!"}, {"damage_taken", _}, {"damage_taken", _}] =
             told(met.(%{}) |> message(24, blow) |> message(24, blow))

    assert [{"damage_taken", _}] = told(message(met.(%{"party" => true}), 24, blow))
    assert [{"damage_taken", _}] = told(message(24, "You lose 2 hitpoints due to an attack by a rat."))
  end

  test "follows a trade and remembers a window" do
    offer = %{"kind" => "trade", "type" => 1, "author" => "Ana", "text" => "a sword"}

    diary =
      diary()
      |> hear(offer)
      |> hear(%{offer | "type" => 2, "text" => "a bag"} |> Map.put("extra", %{"contents" => "3 gold"}))

    assert diary.trade == [partner: "Ana", offers: ["a sword"], receives: ["a bag"]]
    assert {"trade_offer", "Ana offers you a bag containing 3 gold."} = List.last(told(diary))
    diary = hear(diary, %{"kind" => "trade_close"})
    assert diary.trade == nil and List.last(told(diary)) == {"trade_closed", "The trade window closed."}
    assert hear(diary, %{"kind" => "trade_close"}) == diary

    assert [{"trade_offer", "Ana wants to trade with you. Look with" <> _}] =
             told(message(19, "Ana wants to trade with you."))

    window = %{
      "kind" => "modal",
      "type" => 77,
      "author" => "Reward",
      "text" => "Choose",
      "extra" => %{"button:1" => "Ok", "choice:2" => "Sword"}
    }

    assert hear(window).modal == [
             id: 77,
             title: "Reward",
             text: "Choose",
             buttons: %{"1" => "Ok"},
             choices: %{"2" => "Sword"}
           ]
  end

  test "tells news once, and only the notable" do
    diary = diary() |> message(24, "You lose 5 hitpoints.") |> hear(%{"kind" => "owner", "text" => "go"})
    assert {[%{type: "owner_message"} = event], diary} = Diary.unread(diary)
    assert {[], _} = Diary.unread(diary)

    assert [seq: 2, secondsAgo: 0, type: "owner_message", text: "Your owner says: go", data: [text: "go"]] =
             Diary.brief(event)
  end

  test "dying is not leaving" do
    diary = hear(%{"kind" => "death"})
    assert Diary.lost(diary) == diary
    assert [{"died", _}] = told(diary)
    assert [{"left_world", _}] = told(Diary.lost(diary()))
    assert [{"respawned", "You are back in the world at " <> _}] = told(Diary.back(diary(), @me))
  end
end
