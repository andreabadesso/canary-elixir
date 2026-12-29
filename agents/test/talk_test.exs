defmodule Agents.TalkTest do
  use ExUnit.Case, async: true
  alias Agents.{Cast, Memory, Talk}

  setup_all do: FakeAtlas.share()

  test "whoever is called answers, otherwise the closest" do
    mine = {100, 100, 7}
    near = {101, 100, 7}
    far = {105, 100, 7}
    others = [{"Luma Rasante", {103, 100, 7}}]
    assert Talk.for_me?("Zeca Trovao", "e ai Zéca!", far, others, mine)
    refute Talk.for_me?("Zeca Trovao", "oi luma", near, others, mine)
    assert Talk.for_me?("Zeca Trovao", "oi", near, others, mine)
    refute Talk.for_me?("Zeca Trovao", "oi", far, others, mine)
    assert Talk.for_me?("Zeca Trovao", "oi", nil, others, mine)
    # As close as each other: the first by name, and nobody else.
    middle = {101, 100, 7}
    both = [{"Zeca Trovao", {100, 100, 7}}, {"Luma Rasante", {102, 100, 7}}]

    assert for({name, at} <- both, Talk.for_me?(name, "oi", middle, List.keydelete(both, name, 0), at), do: name) == [
             "Luma Rasante"
           ]
  end

  test "of an answer only what was asked for is kept" do
    decision =
      Talk.decision(%{
        "say" => "  oi\n tudo  bem ",
        "do" => "give_gold",
        "remember" => 7,
        "about_player" => "",
        "lookup" => "x",
        "way" => ""
      })

    assert decision == %{say: "oi tudo bem", do: "chat", remember: nil, about_player: nil, lookup: [], way: nil}

    decision =
      Talk.decision(%{
        "say" => String.duplicate("á", 300),
        "do" => "follow",
        "lookup" => ["rat", "bat"],
        "way" => "Thais"
      })

    assert %{do: "follow", lookup: ["rat", "bat"], way: "Thais"} = decision
    assert String.length(decision.say) == 180
    assert Talk.decision(%{"lookup" => [1]}).lookup == []
    assert Talk.decision(%{"lookup" => List.duplicate("x", 5)}).lookup == []
    assert Talk.decision(%{"way" => String.duplicate("x", 61)}).way == nil
  end

  test "long texts become lines that end where a sentence or a word does" do
    assert Talk.lines("oi") == ["oi"]
    sentence = String.duplicate("a", 90) <> ". "
    assert Talk.lines(sentence <> sentence <> sentence) == [String.trim(sentence <> sentence), String.trim(sentence)]
    words = String.duplicate("palavra ", 40)
    [first, second] = Talk.lines(words)
    assert String.ends_with?(first, "palavra") and String.ends_with?(second, "palavra")
    assert length(Talk.lines(String.duplicate("x", 2_000))) == 4
  end

  test "no line casts a spell or commands the server" do
    assert Talk.lines("Exura Gran") == []
    assert Talk.lines("!bencao") == []
    assert Talk.lines("/god") == []
    assert Talk.lines(String.duplicate("a", 195) <> ". exura gran") == [String.duplicate("a", 195) <> "."]
  end

  test "the prompt tells where, who and what was said" do
    me = Map.merge(FakeWorld.body("Zeca Trovao", 12, "Knight"), %{"hp" => 100})
    memory = %{diary: Enum.map(1..8, &"dia #{&1}"), people: [{"Ana", "gente boa"}]}
    prompt = Talk.prompt(me, ~N[2025-01-01 09:05:00], "Ana", memory, Enum.map(1..12, &"Ana: #{&1}"))

    assert prompt ==
             "Agora: 09:05. Você está em central Thais, level 12, vida 100/245.\nO que você acha de Ana: gente boa.\n" <>
               "Lembranças:\n- dia 3\n- dia 4\n- dia 5\n- dia 6\n- dia 7\n- dia 8\nConversa:\n" <>
               Enum.map_join(3..12, "\n", &"Ana: #{&1}")

    assert Talk.prompt(me, ~N[2025-01-01 09:05:00], "Bia", Memory.new(), ["Bia: oi"]) =~
             "Você ainda não conhece Bia.\nConversa:\nBia: oi"
  end

  test "hours of the day, also past midnight" do
    late = %{hours: {14, 8}}
    assert Enum.filter(0..23, &Cast.awake?(late, &1)) == Enum.to_list(0..7) ++ Enum.to_list(14..23)
    assert Enum.filter(0..23, &Cast.awake?(%{hours: {5, 9}}, &1)) == [5, 6, 7, 8]
    assert Cast.login("Dona Iracema") == "sintetico-dona-iracema"
  end

  test "memories are read as the gateway writes them, and written back the same" do
    text = ~s({"diary":["um","dois \\"x\\""],"people":{"Zé":"a","Ana":"b"}})
    memory = Memory.read(text)
    assert memory == %{diary: ["um", "dois \"x\""], people: [{"Zé", "a"}, {"Ana", "b"}], deadly: []}
    assert Memory.write(memory) == text
    assert Memory.read(nil) == Memory.new()
    assert Memory.read("{}") == Memory.new()

    # The places that killed it, of which the gateway knows nothing.
    placed = %{memory | deadly: [{{100, 200, 7}, 1_798_000_000_000}]}
    assert Memory.write(placed) == String.trim_trailing(text, "}") <> ~s(},"deadly":[[100,200,7,1798000000000]]})
    assert Memory.read(Memory.write(placed)) == placed

    # The last met is the last forgotten.
    memory = Memory.add(memory, "Zé", %{remember: nil, about_player: "c"})
    assert memory.people == [{"Ana", "b"}, {"Zé", "c"}]
    full = Enum.reduce(1..40, memory, &Memory.add(&2, "P#{&1}", %{remember: "r#{&1}", about_player: "x"}))
    assert length(full.people) == 30 and length(full.diary) == 14 and List.last(full.diary) == "r40"
  end
end
