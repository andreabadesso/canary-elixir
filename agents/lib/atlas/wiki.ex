defmodule Atlas.Wiki do
  @moduledoc """
  A copy of TibiaWiki to search in. It stays in one file, made by `Atlas.WikiBaker`, that
  is read where a search needs it, so it takes no memory between searches.

  The words are stemmed and the passages ranked as SQLite's FTS5 does, which the gateway
  searches with (gateway/src/wiki/sage.ts), so that both find the same.

  The file: the length of a header and the header, which says where the parts are.

    * `rows` - for each passage how long it is, how much its article counts, and its text:
      the block and the place in it
    * `words` - each stem with the passages that have it
    * `names` - each name of an article, in small letters, with its first passage
    * `hunts` - what the wiki advises about hunting places
    * `spots` - where the subject of an article is, by its title in small letters
    * `blocks` - the texts, some at a time and compressed
  """
  import Bitwise

  @k1 1.2
  @b 0.75
  # So many are looked at for each way to search, and so many words of a question count.
  @most 40
  @words 12
  @stop ~w(a an the of in on at to for with and or is are was be by from where what which how who when that this
           there i you it do does can tibia tibiawiki wiki place places)

  @doc """
  The passages that fit a question best, `%{title: _, section: _, text: _}`, at most two of
  an article; nothing without a file.
  """
  def search(file, question, limit) do
    with [_ | _] = words <- words(question), do: read_in(file, [], &find(&1, question, words, limit))
  end

  @doc "The hunting places as the wiki has them: `{title, city, place, knight, paladin, mage, exp, loot}`."
  def hunts(file), do: read_in(file, [], &(&1 |> entry(:hunts, 0) |> :zlib.unzip() |> :erlang.binary_to_term()))

  @doc """
  The article with one of these names, `{title, spot}`, or nil. The spot, `{at, monster, city}`,
  says where its subject is, who lives there and what town is next to it, as far as the
  wiki knows; it may be nil.
  """
  def place(file, names) do
    read_in(file, nil, fn wiki ->
      # The first of them in the alphabet, as there.
      names = names |> Enum.map(&String.downcase(&1, :ascii)) |> Enum.sort()

      if first = Enum.find_value(names, &article(wiki, &1)) do
        title = title(wiki, first)
        spot = look_up(wiki, :spots, String.downcase(title, :ascii))
        {title, spot && :erlang.binary_to_term(spot)}
      end
    end)
  end

  defp read_in(file, without, read) do
    case :file.open(file, [:read, :raw, :binary]) do
      {:ok, io} ->
        try do
          read.(open(io))
        after
          :file.close(io)
        end

      _ ->
        without
    end
  end

  defp open(io) do
    {:ok, <<size::32>>} = :file.pread(io, 0, 4)
    {:ok, header} = :file.pread(io, 4, size)
    header |> :erlang.binary_to_term([:safe]) |> Map.merge(%{io: io, base: 4 + size})
  end

  defp find(wiki, question, words, limit) do
    lists = for word <- words, do: passages(wiki, stem(word))
    # Everything at once is a better sign than a lot of one word.
    all = lists |> Enum.map(&MapSet.new(&1, fn {row, _} -> row end)) |> Enum.reduce(&MapSet.intersection/2)
    ranked = rank(wiki, lists)
    both = Stream.filter(ranked, &(&1 in all))

    [named(wiki, question), Stream.take(both, @most), Stream.take(ranked, @most)]
    |> Stream.concat()
    |> Stream.transform({%{}, MapSet.new(), %{}}, fn row, {times, used, blocks} ->
      {passage, blocks} = text(wiki, row, blocks)
      count = Map.get(times, passage.title, 0)

      if count >= 2 or passage.text in used,
        do: {[], {times, used, blocks}},
        else: {[passage], {Map.put(times, passage.title, count + 1), MapSet.put(used, passage.text), blocks}}
    end)
    |> Enum.take(limit)
  end

  # ---- the words of a question

  defp words(question) do
    plain = question |> String.normalize(:nfd) |> String.replace(~r/[\x{300}-\x{36f}]/u, "") |> String.downcase()

    for([word] <- Regex.scan(~r/[a-z0-9]+/, plain), byte_size(word) > 1 and word not in @stop, do: word)
    |> Enum.uniq()
    |> Enum.take(@words)
  end

  # First passages of articles called by name, longest names first.
  defp named(wiki, question) do
    words = question |> String.replace(~r/["?!,;]/, " ") |> String.trim() |> String.split(~r/\s+/) |> Enum.take(@words)
    count = length(words)

    spans = for size <- min(6, count)..1//-1, from <- 0..(count - size), do: from..(from + size - 1)

    {found, _} =
      Enum.reduce(spans, {[], MapSet.new()}, fn span, {found, taken} ->
        name = words |> Enum.slice(span) |> Enum.join(" ")

        with false <- Enum.any?(span, &(&1 in taken)) or String.downcase(name) in @stop,
             first when first != nil <- article(wiki, name),
             # A single common word is seldom meant as a name.
             true <- Range.size(span) > 1 or count <= 2 or name =~ ~r/\A[A-Z]/ do
          way = article(wiki, "Route:" <> title(wiki, first))
          {found ++ Enum.reject([way, first], &(&1 == nil or &1 in found)), Enum.into(span, taken)}
        else
          _ -> {found, taken}
        end
      end)

    for first <- Enum.take(found, 3),
        row <- [first, first + 1],
        row <= wiki.count,
        row == first or title(wiki, row) == title(wiki, first),
        do: row
  end

  defp article(wiki, name) do
    with <<first::24>> <- look_up(wiki, :names, String.downcase(name, :ascii)), do: first
  end

  defp title(wiki, row), do: wiki |> text(row, %{}) |> elem(0) |> Map.fetch!(:title)

  # ---- ranking

  # `[{row, weight}]`: a word counts more in a title than in a text.
  defp passages(wiki, stem), do: unpack(look_up(wiki, :words, stem) || "", 0, [])

  defp unpack("", _, rows), do: Enum.reverse(rows)

  defp unpack(packed, row, rows) do
    {step, packed} = number(packed, 0, 0)
    {weight, packed} = number(packed, 0, 0)
    unpack(packed, row + step, [{row + step, weight} | rows])
  end

  defp number(<<1::1, part::7, rest::binary>>, sum, shift), do: number(rest, sum ||| part <<< shift, shift + 7)
  defp number(<<0::1, part::7, rest::binary>>, sum, shift), do: {sum ||| part <<< shift, rest}

  # BM25, the sum taken in the same order as there.
  defp rank(wiki, lists) do
    rows = part(wiki, :rows)

    lists
    |> Enum.reduce(%{}, fn list, scores ->
      found = length(list)
      rarity = max(:math.log((wiki.count - found + 0.5) / (found + 0.5)), 1.0e-6)

      Enum.reduce(list, scores, fn {row, weight}, scores ->
        <<length::16, _::binary>> = binary_part(rows, (row - 1) * 6, 6)
        score = rarity * (weight * (@k1 + 1.0) / (weight + @k1 * (1 - @b + @b * length / wiki.average)))
        Map.update(scores, row, 0.0 + score, &(&1 + score))
      end)
    end)
    |> Enum.map(fn {row, score} -> {-score * (:binary.at(rows, (row - 1) * 6 + 2) / 100), row} end)
    |> Enum.sort()
    |> Enum.map(&elem(&1, 1))
  end

  # ---- the file

  defp text(wiki, row, blocks) do
    <<_::24, block::16, at::8>> = read(wiki, elem(wiki.rows, 0) + (row - 1) * 6, 6)

    blocks =
      Map.put_new_lazy(blocks, block, fn ->
        wiki |> entry(:blocks, block) |> :zlib.unzip() |> :erlang.binary_to_term()
      end)

    {title, section, text} = elem(blocks[block], at)
    {%{title: title, section: section, text: text}, blocks}
  end

  # What is written next to a key, or nil. A table is where its entries begin, one more for
  # the end, and then the entries, sorted by key.
  defp look_up(wiki, table, key), do: halve(wiki, table, key, 0, wiki[table] |> elem(2))

  defp halve(_, _, _, from, to) when from >= to, do: nil

  defp halve(wiki, table, key, from, to) do
    middle = div(from + to, 2)
    <<size::16, entry::binary>> = entry(wiki, table, middle)
    <<other::binary-size(^size), value::binary>> = entry

    cond do
      other == key -> value
      other < key -> halve(wiki, table, key, middle + 1, to)
      true -> halve(wiki, table, key, from, middle)
    end
  end

  defp entry(wiki, table, number) do
    {at, _, count} = wiki[table]
    <<from::32, to::32>> = read(wiki, at + number * 4, 8)
    read(wiki, at + (count + 1) * 4 + from, to - from)
  end

  defp part(wiki, table) do
    {at, size, _} = wiki[table]
    read(wiki, at, size)
  end

  defp read(_, _, 0), do: ""

  defp read(wiki, at, size) do
    {:ok, data} = :file.pread(wiki.io, wiki.base + at, size)
    data
  end

  # ---- stems: Porter's, in FTS5's reading

  @second [
    ational: "ate",
    tional: "tion",
    enci: "ence",
    anci: "ance",
    izer: "ize",
    logi: "log",
    bli: "ble",
    alli: "al",
    entli: "ent",
    eli: "e",
    ousli: "ous",
    ization: "ize",
    ation: "ate",
    ator: "ate",
    alism: "al",
    iveness: "ive",
    fulness: "ful",
    ousness: "ous",
    aliti: "al",
    iviti: "ive",
    biliti: "ble"
  ]
  @third [icate: "ic", ative: "", alize: "al", iciti: "ic", ical: "ic", ful: "", ness: ""]
  @fourth ~w(al ance ence er ic able ible ant ement ment ent ion ou ism ate iti ous ive ize)

  @doc "What a word has in common with its other forms, the word being in small letters without accents."
  def stem(word) when byte_size(word) < 3 or byte_size(word) > 64, do: word

  def stem(word) do
    word |> plural() |> past() |> final_y() |> swap(@second) |> swap(@third) |> strip() |> final_e() |> final_l()
  end

  defp plural(word) do
    cond do
      ends?(word, "sses") and byte_size(word) > 4 -> cut(word, 2)
      ends?(word, "ies") and byte_size(word) > 3 -> cut(word, 2)
      ends?(word, "s") and not ends?(word, "ss") -> cut(word, 1)
      true -> word
    end
  end

  defp past(word) do
    cond do
      ends?(word, "eed") -> if(byte_size(word) > 3 and measure(cut(word, 3)) > 0, do: cut(word, 1), else: word)
      ends?(word, "ed") and vowel?(cut(word, 2)) -> word |> cut(2) |> mend()
      ends?(word, "ing") and vowel?(cut(word, 3)) -> word |> cut(3) |> mend()
      true -> word
    end
  end

  defp mend(word) do
    cond do
      ends?(word, ["at", "bl", "iz"]) -> word <> "e"
      double?(word) and not ends?(word, ["l", "s", "z"]) -> cut(word, 1)
      measure(word) == 1 and short?(word) -> word <> "e"
      true -> word
    end
  end

  defp final_y(word), do: if(ends?(word, "y") and vowel?(cut(word, 1)), do: cut(word, 1) <> "i", else: word)

  defp swap(word, endings) do
    # The first that fits is the only one tried.
    with {ending, other} <- Enum.find(endings, fn {ending, _} -> longer?(word, Atom.to_string(ending)) end),
         rest = cut(word, byte_size(Atom.to_string(ending))),
         true <- measure(rest) > 0,
         do: rest <> other,
         else: (_ -> word)
  end

  defp strip(word) do
    with ending when ending != nil <-
           Enum.find(@fourth, &(longer?(word, &1) and (&1 != "ion" or word =~ ~r/[st]ion\z/))),
         rest = cut(word, byte_size(ending)),
         true <- measure(rest) > 1,
         do: rest,
         else: (_ -> word)
  end

  defp final_e(word) do
    rest = cut(word, 1)
    if ends?(word, "e") and (measure(rest) > 1 or (measure(rest) == 1 and not short?(rest))), do: rest, else: word
  end

  defp final_l(word), do: if(ends?(word, "ll") and measure(cut(word, 1)) > 1, do: cut(word, 1), else: word)

  defp ends?(word, endings), do: String.ends_with?(word, endings)
  defp longer?(word, ending), do: byte_size(word) > byte_size(ending) and ends?(word, ending)
  defp cut(word, count), do: binary_part(word, 0, byte_size(word) - count)

  # Whether each letter is a vowel; y is one after a consonant.
  defp vowels(word), do: vowels(word, false, [])
  defp vowels("", _, all), do: Enum.reverse(all)

  defp vowels(<<?y, rest::binary>>, before, all),
    do: vowels(rest, before == false and all != [], [before == false and all != [] | all])

  defp vowels(<<letter, rest::binary>>, _, all), do: vowels(rest, letter in ~c"aeiou", [letter in ~c"aeiou" | all])

  defp vowel?(word), do: true in vowels(word)
  # How often a consonant follows a vowel.
  defp measure(word) do
    letters = vowels(word)
    letters |> Enum.zip(Enum.drop(letters, 1)) |> Enum.count(&(&1 == {true, false}))
  end

  defp double?(word) do
    size = byte_size(word)
    size > 1 and :binary.at(word, size - 1) == :binary.at(word, size - 2) and List.last(vowels(word)) == false
  end

  # Ends like "hop": consonant, vowel, consonant other than w, x and y.
  defp short?(word),
    do: match?([false, true, false | _], Enum.reverse(vowels(word))) and not ends?(word, ["w", "x", "y"])
end
