defmodule Agents.Hunting.Formation do
  @moduledoc """
  Standing on exact tiles: lines, places next to somebody, and the marked floors of
  quests where every player needs one of their own.

  Whoever stands somewhere is `%{id: _, name: _, role: _, at: tile}`; the leader comes
  apart from the others.
  """
  alias Agents.Hunting.Talks
  import Agents.Hunting.Ground, only: [gap: 2, sign: 1]

  # The first tile is the only one from which the lever can be reached.
  @rites [
    %{
      name: ~S/\b(the )?(an+i|ni)h?ilator\b|\banihi?\b/,
      z: 13,
      level: 100,
      tiles: for(x <- [33225, 33224, 33223, 33222], do: {x, 31671}),
      lever: {33226, 31671}
    }
  ]
  @reach 12

  @words %{
    "knight" => :knight,
    "kina" => :knight,
    "ek" => :knight,
    "druid" => :druid,
    "druida" => :druid,
    "ed" => :druid,
    "paladin" => :paladin,
    "pala" => :paladin,
    "rp" => :paladin,
    "mago" => :mage,
    "sorcerer" => :mage,
    "ms" => :mage,
    "monk" => :monk
  }

  @doc """
  Orders about places: `:line`, `:lever`, `{:come, who}`, `{:beside, who, whom}`, or nil.
  Anything unclear is left to others.
  """
  def placing(text, others) do
    words = Talks.plainly(text)

    cond do
      words =~ ~r/^(pode |vai |knight |kina )*(puxa|puxar|aciona)( ai| ja)?( a)?( alavanca| lever)?( ai| ja)?$/ ->
        :lever

      place = behind_whom(words) ->
        beside(place, others)

      who = called(words, others) ->
        {:come, who}

      line?(words) ->
        :line

      true ->
        nil
    end
  end

  defp behind_whom(words) do
    Regex.run(~r/^(?:o |a )?(.+?) (?:fica|fique|vai|vem|vai la|cola)? ?(?:pra |para )?atras d[aeo]s? (.+)$/, words) ||
      Regex.run(~r/^(?:fica|vai|vem) (.+?) atras d[aeo]s? (.+)$/, words)
  end

  defp beside([_, who, whom], others) do
    {who, whom} = {somebody(who, others), somebody(whom, others)}
    if who && whom && who != whom, do: {:beside, who, whom}
  end

  defp called(words, others) do
    with [_, name] <-
           Regex.run(~r/^(?:vem|vem ca|volta|cola aqui) (.+)$/, words) ||
             Regex.run(~r/^(.+?) (?:vem|vem ca|vem aqui|volta|cola aqui|cola em mim)$/, words),
         do: somebody(name, others)
  end

  defp line?(words) do
    words =~ ~r/\b(em|na|uma|a|faz|facam|forma|formem) (fila|linha|formacao)\b(?! de frente)/ or
      words =~ ~r/\b(suas|nas|em) posic(ao|oes)\b/ or
      (Enum.any?(@rites, &(words =~ Regex.compile!(&1.name))) and
         words =~ ~r/\b(vamos|bora|fazer|fiquem|fica|posicao|pisos?|quadrados?|prepara\w*)\b/)
  end

  defp somebody(text, others) do
    said = String.replace(text, ~r/^(o|a|os|as) /, "")

    Enum.find(others, fn one ->
      name = String.downcase(one.name)
      name == said or said in String.split(name, " ") or @words[said] == one.role
    end)
  end

  @doc "The marked floor close to a place, if there is one."
  def rite_near({x, y, z}),
    do: Enum.find(@rites, &(&1.z == z and Enum.any?(&1.tiles, fn tile -> gap(tile, {x, y}) <= @reach end)))

  @doc """
  Everybody a tile, `{rite or nil, %{id => tile}}`: whoever already stands on one keeps
  it. `leader` has its place with the floor, `open?` tells where one can stand.
  """
  def line_up(%{at: {x, y, _} = place}, others, open?) do
    case rite_near(place) do
      nil -> {nil, others |> assign(line({x, y}, others, open?), %{})}
      rite -> {rite, marked(rite, {x, y}, others)}
    end
  end

  defp line({x, y} = leader, others, open?) do
    for {dx, dy} <- [{1, 0}, {-1, 0}, {0, 1}, {0, -1}] do
      Stream.iterate(1, &(&1 + 1))
      |> Stream.take(length(others))
      |> Stream.map(&{x + dx * &1, y + dy * &1})
      |> Enum.take_while(open?)
    end
    |> Enum.min_by(fn tiles ->
      last = List.last(tiles) || leader
      {-length(tiles), Enum.sum_by(others, &gap(&1.at, last))}
    end)
  end

  defp marked(rite, leader, others) do
    # A tile is left for the leader.
    own = Enum.find(rite.tiles, Enum.at(rite.tiles, 2), &(&1 == leader))
    tiles = List.delete(rite.tiles, own)
    knight = Enum.find(others, &(&1.role == :knight))

    # Whoever pulls the lever lands beside the monsters.
    if knight && own != hd(rite.tiles),
      do: others |> List.delete(knight) |> assign(List.delete(tiles, hd(rite.tiles)), %{knight.id => hd(rite.tiles)}),
      else: assign(others, tiles, %{})
  end

  # The shortest ways first.
  defp assign(people, tiles, given) do
    for(one <- people, tile <- tiles, do: {gap(one.at, tile), one.id, tile})
    |> Enum.sort_by(&elem(&1, 0))
    |> Enum.reduce({given, tiles}, fn {_, id, tile}, {given, left} ->
      if is_map_key(given, id) or tile not in left,
        do: {given, left},
        else: {Map.put(given, id, tile), List.delete(left, tile)}
    end)
    |> elem(0)
  end

  @doc "The tile next to somebody, on the side away from the leader, or nil."
  def behind(%{at: {x, y} = whom}, {lx, ly} = leader, open?) do
    {dx, dy} = {x - lx, y - ly}

    straight =
      if abs(dx) >= abs(dy), do: {x + if(dx == 0, do: 1, else: sign(dx)), y}, else: {x, y + sign(dy)}

    around =
      for i <- -1..1, j <- -1..1, {i, j} != {0, 0}, gap({x + i, y + j}, leader) > gap(whom, leader), do: {x + i, y + j}

    Enum.find([straight | around], open?)
  end
end
