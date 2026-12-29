defmodule Atlas.WikiBaker do
  @moduledoc """
  Makes the file of `Atlas.Wiki` out of what is in the gateway's copy,
  `gateway/data/wiki.sqlite`; see nix/packages/atlas.nix.
  """
  import Bitwise
  alias Atlas.Wiki

  # The columns weigh so much: title, other names, section, text.
  @weights [12, 8, 3, 1]
  # Texts are compressed together until there is so much of them.
  @block 48_000

  @doc "From a directory with `rows`, `names`, `hunts` and `spots`, each line a list as `bake/5` takes them."
  def run(from, to) do
    read = fn name -> from |> Path.join(name) |> File.stream!() |> Enum.map(&(&1 |> JSON.decode!())) end
    bake(read.("rows"), read.("names"), read.("hunts"), read.("spots"), to)
  end

  @doc """
  `rows`: `[id, title, names, section, body]`; `names`: `[name, first]`; `hunts`, the hunting
  places: `[title, city, place, knight, paladin, mage, exp, loot]`; `spots`, where the subject
  of an article is: `[title, x, y, z, monster, city]`.
  """
  def bake(rows, names, hunts, spots, to) do
    titles = MapSet.new(hunts, &hd/1)
    blocks = blocks(rows)
    # Each passage: its words and how much they weigh, and how many there are.
    counted = for [_ | columns] <- rows, do: count(columns)

    passages =
      for {[_, title | _], {_, length}, {block, at}} <- Enum.zip([rows, counted, places(blocks)]), into: "" do
        <<min(length, 65_535)::16, share(title, titles)::8, block::16, at::8>>
      end

    words =
      for {{weights, _}, row} <- Enum.with_index(counted, 1), {stem, weight} <- weights, reduce: %{} do
        all -> Map.update(all, stem, [{row, weight}], &[{row, weight} | &1])
      end

    parts = [
      rows: {passages, length(rows)},
      words: table(for {stem, list} <- Enum.sort(words), do: [<<byte_size(stem)::16>>, stem, pack(list)]),
      names:
        table(
          for {name, first} <-
                names |> Enum.map(fn [name, first] -> {String.downcase(name, :ascii), first} end) |> Enum.sort(),
              do: [<<byte_size(name)::16>>, name, <<first::24>>]
        ),
      hunts: table([hunts |> Enum.map(&List.to_tuple/1) |> :erlang.term_to_binary() |> :zlib.zip()]),
      spots:
        table(
          for [title, x, y, z, monster, city] <- Enum.sort_by(spots, &String.downcase(hd(&1), :ascii)) do
            title = String.downcase(title, :ascii)
            at = if x not in [nil, 0], do: {x, y, z}
            [<<byte_size(title)::16>>, title, :erlang.term_to_binary({at, monster, city})]
          end
        ),
      blocks: table(for block <- blocks, do: block |> List.to_tuple() |> :erlang.term_to_binary() |> :zlib.zip())
    ]

    {places, _} =
      Enum.map_reduce(parts, 0, fn {name, {data, count}}, at ->
        {{name, {at, byte_size(data), count}}, at + byte_size(data)}
      end)

    lengths = for {_, length} <- counted, do: length

    header =
      places
      |> Map.new()
      |> Map.merge(%{count: length(rows), average: Enum.sum(lengths) / length(rows)})
      |> :erlang.term_to_binary([:deterministic])

    File.write!(to, [<<byte_size(header)::32>>, header | for({_, {data, _}} <- parts, do: data)])
  end

  # In hundredths. Books and trophies seldom are the answer, hunting places often.
  defp share(title, hunts) do
    small = String.downcase(title, :ascii)

    cond do
      String.ends_with?(small, ["(book)", "(wall)", "soul core", " npcs"]) or small =~ "trophy" -> 50
      title in hunts -> 125
      true -> 100
    end
  end

  defp blocks(rows) do
    texts = for [_, title, _, section, body] <- rows, do: {title, section, body}

    Enum.chunk_while(
      texts,
      {[], 0},
      fn {_, _, body} = text, {block, size} ->
        if size > @block or length(block) == 255,
          do: {:cont, Enum.reverse(block), {[text], byte_size(body)}},
          else: {:cont, {[text | block], size + byte_size(body)}}
      end,
      fn {block, _} -> {:cont, Enum.reverse(block), nil} end
    )
  end

  defp places(blocks),
    do: for({block, number} <- Enum.with_index(blocks), {_, at} <- Enum.with_index(block), do: {number, at})

  defp table(entries) do
    {begins, end_} = Enum.map_reduce(entries, 0, &{&2, &2 + IO.iodata_length(&1)})
    {IO.iodata_to_binary([for(at <- begins ++ [end_], do: <<at::32>>) | entries]), length(entries)}
  end

  # Later passages come first in the list.
  defp pack(list) do
    {packed, _} =
      list
      |> Enum.reverse()
      |> Enum.map_reduce(0, fn {row, weight}, before -> {[number(row - before), number(weight)], row} end)

    packed
  end

  defp number(value) when value < 128, do: <<value>>
  defp number(value), do: [<<1::1, value::7>>, number(value >>> 7)]

  # ---- words

  defp count(columns) do
    for {text, weight} <- Enum.zip(columns, @weights), stem <- stems(text), reduce: {%{}, 0} do
      {weights, length} -> {Map.update(weights, stem, weight, &(&1 + weight)), length + 1}
    end
  end

  @doc "The stems of a text, as FTS5 has them with `porter unicode61 remove_diacritics 2`."
  def stems(text) do
    # The arrow counts there, too, for whatever reason.
    for [word] <- Regex.scan(~r/[\p{L}\p{N}\p{Co}\x{1F846}][\p{L}\p{N}\p{Co}\p{Mn}\x{1F846}]*/u, text) do
      # Most come again and again.
      with nil <- Process.get({__MODULE__, word}) do
        stem = word |> String.downcase() |> String.normalize(:nfd) |> String.replace(~r/\p{Mn}/u, "") |> Wiki.stem()
        Process.put({__MODULE__, word}, stem)
        stem
      end
    end
  end
end
