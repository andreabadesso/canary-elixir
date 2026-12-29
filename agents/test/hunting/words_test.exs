defmodule Agents.Hunting.WordsTest do
  @moduledoc "What the leader says and what the model reads, as in the gateway: written by parity/words.ts."
  use ExUnit.Case, async: true
  alias Agents.Hunting.{Brain, Formation, Recording, Strategist, Talks}

  @told __DIR__ |> Path.join("words.json") |> File.read!() |> JSON.decode!()
  @present [:knight, :druid, :paladin, :mage]

  setup_all do: FakeAtlas.share()

  # Through JSON, for atoms and tiles to look alike on both sides; nothing is the same as nil.
  defp plain(term), do: term |> JSON.encode!() |> JSON.decode!() |> bare()
  defp bare(map) when is_map(map), do: for({k, v} <- map, v != nil, into: %{}, do: {k, bare(v)})
  defp bare(list) when is_list(list), do: Enum.map(list, &bare/1)
  defp bare(other), do: other

  defp others do
    for one <- tl(@told["party"]),
        do: %{id: one["id"], name: one["name"], role: String.to_existing_atom(one["role"]), at: {one["x"], one["y"]}}
  end

  test "the model is told the same" do
    assert Talks.system() == @told["system"]
  end

  test "orders by rule and about places" do
    for [text, answer, wish] <- @told["sentences"] do
      assert {text, bare(plain(Talks.by_rule(text, @present)))} == {text, bare(answer)}

      wanted =
        case wish do
          nil -> nil
          ["come", who, _] -> {:come, who}
          ["beside", who, whom] -> {:beside, who, whom}
          [what, _, _] -> String.to_existing_atom(what)
        end

      got =
        case Formation.placing(text, others()) do
          {:come, who} -> {:come, who.id}
          {:beside, who, whom} -> {:beside, who.id, whom.id}
          other -> other
        end

      assert {text, got} == {text, wanted}
    end
  end

  test "answers of the model become an agreement, which survives the disk" do
    spots = Map.new(@told["spots"], fn {role, %{"x" => x, "y" => y}} -> {String.to_existing_atom(role), {x, y}} end)

    Enum.reduce(@told["talk"], %{}, fn given, agreement ->
      answer = Talks.read(given["raw"])
      assert bare(plain(answer)) == bare(given["answer"])
      agreement = Talks.agree(agreement, answer, spots)
      assert plain(Talks.to_json(agreement)) == given["agreement"]
      assert agreement |> Talks.to_json() |> plain() |> Talks.from_json() == agreement
      # The gateway names the fields in the order they were agreed.
      words = &(&1 |> String.split(~r/[;: ]+/) |> Enum.sort())
      assert words.(Talks.summary(agreement)) == words.(given["summary"])
      agreement
    end)
  end

  test "places in a line, on marked tiles and behind somebody" do
    walls =
      MapSet.new(@told["walls"], fn wall ->
        wall |> String.split(",") |> Enum.map(&String.to_integer/1) |> List.to_tuple()
      end)

    for %{"lead" => [x, y, z], "count" => count} = given <- @told["lines"] do
      others = for one <- Enum.take(others(), count), {ox, oy} = one.at, do: %{one | at: {ox - 100 + x, oy - 100 + y}}

      {rite, at} =
        Formation.line_up(%{at: {x, y, z}}, others, fn {tx, ty} -> {tx - x + 100, ty - y + 100} not in walls end)

      assert {rite != nil, for({id, {tx, ty}} <- Enum.sort(at), do: [id, tx, ty])} == {given["rite"], given["at"]}
    end

    for [id, tile] <- @told["behind"] do
      whom = Enum.find(others(), &(&1.id == id))
      assert Formation.behind(whom, {100, 100}, &(&1 not in walls)) == if(tile, do: List.to_tuple(tile))
    end
  end

  @tag :recording
  test "the strategist sees the same areas and says the same about them" do
    wanted = Enum.group_by(@told["described"], & &1["hunt"])

    for {hunt, number} <- Enum.with_index(Recording.hunts()), wanted[number] do
      told = Map.new(wanted[number], &{&1["scene"], &1})

      hunt["scenes"]
      |> Enum.with_index()
      |> Enum.reduce(Recording.plain_brain(hunt), fn {given, index}, brain ->
        scene = Recording.scene(given)
        {_, brain} = Brain.think(brain, scene)

        if told[index] do
          lead = hd(scene.units)
          around = Strategist.areas(brain, lead.at, scene.now)
          assert Enum.map(around, &[&1.letter, elem(&1.at, 0), elem(&1.at, 1)]) == told[index]["areas"]
          assert Strategist.describe(scene, brain, lead, around, "Nota.") == told[index]["text"]
        end

        brain
      end)
    end
  end

  test "a plan bends the habits inside their limits" do
    for [params, stance, bent] <- @told["bend"] do
      params = Map.new(params, fn {key, value} -> {String.to_atom(key), value} end)
      for {name, value} <- Strategist.bend(params, String.to_atom(stance)), do: assert(value == bent["#{name}"])
    end
  end
end
