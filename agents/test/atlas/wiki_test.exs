defmodule Atlas.WikiTest do
  use ExUnit.Case, async: true
  alias Atlas.{Wiki, WikiBaker}

  # The answers are those of SQLite: gateway/test/wiki.test.ts writes them down.
  @small Path.join(__DIR__, "wiki.json") |> File.read!() |> JSON.decode!()

  @tag :tmp_dir
  test "finds what the gateway finds, in the same order", %{tmp_dir: directory} do
    file = Path.join(directory, "wiki.bin")
    WikiBaker.bake(@small["rows"], @small["names"], Enum.map(@small["hunts"], &[&1]), [], file)

    for %{"question" => question, "limit" => limit, "found" => found} <- @small["asked"] do
      assert {question, for(one <- Wiki.search(file, question, limit), do: told(one))} == {question, found}
    end
  end

  @tag :tmp_dir
  test "knows hunting places, and where the subject of an article is", %{tmp_dir: directory} do
    file = Path.join(directory, "wiki.bin")

    rows = [
      [1, "Rookgaard", "", "", "An island."],
      [2, "The Bear Cave", "", "", "Bears."],
      [3, "Zoo", "", "", "Closed."]
    ]

    names = [["rookgaard", 1], ["The Bear Cave", 2], ["Bear Cave", 2], ["Zoo", 3]]

    hunts = [
      ["The Bear Cave", "Rookgaard", "North.", 8, nil, 9, "Good", nil],
      ["Zoo", nil, nil, nil, nil, nil, nil, nil]
    ]

    spots = [["The Bear Cave", 100, 101, 7, "Bear", nil], ["Rookgaard", nil, nil, nil, nil, "Rookgaard"]]
    WikiBaker.bake(rows, names, hunts, spots, file)

    assert Wiki.hunts(file) == Enum.map(hunts, &List.to_tuple/1)
    assert Wiki.place(file, ["the BEAR cave"]) == {"The Bear Cave", {{100, 101, 7}, "Bear", nil}}
    assert Wiki.place(file, ["nothing", "Bear Cave"]) == {"The Bear Cave", {{100, 101, 7}, "Bear", nil}}
    assert Wiki.place(file, ["Rookgaard"]) == {"Rookgaard", {nil, nil, "Rookgaard"}}
    assert Wiki.place(file, ["zoo"]) == {"Zoo", nil}
    assert Wiki.place(file, ["Venore"]) == nil
  end

  test "knows nothing without its file" do
    assert Wiki.search("/nonexistent/wiki.bin", "dragon", 6) == []
    assert Wiki.hunts("/nonexistent/wiki.bin") == []
    assert Wiki.place("/nonexistent/wiki.bin", ["Venore"]) == nil
  end

  test "words are cut to their stems as Porter does" do
    for {word, stem} <- [
          {"caresses", "caress"},
          {"ponies", "poni"},
          {"hopping", "hop"},
          {"hoping", "hope"},
          {"agreed", "agre"},
          {"feed", "feed"},
          {"happy", "happi"},
          {"sky", "sky"},
          {"relational", "relat"},
          {"conditional", "condit"},
          {"formalize", "formal"},
          {"electricity", "electr"},
          {"adoption", "adopt"},
          {"probate", "probat"},
          {"controlling", "control"},
          {"as", "as"}
        ],
        do: assert({word, Wiki.stem(word)} == {word, stem})
  end

  defp told(one), do: Map.new(one, fn {name, value} -> {to_string(name), value} end)
end
