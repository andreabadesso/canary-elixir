defmodule Atlas.Lore do
  @moduledoc "Facts about items, monsters, shops and spells."

  defstruct [:items, :named, :numbers, :npcs, :shops, :foods, :spells, :monsters, :order]

  def health_potions, do: [7876, 266, 236, 239, 7643, 23375]
  def mana_potions, do: [268, 237, 238, 23373]
  def spirit_potions, do: [7642, 23374]

  # ---- items

  def item_name(lore, id), do: Map.get_lazy(lore.items, id, fn -> "item #{id}" end)
  def food?(lore, id), do: id in lore.foods

  @doc "Item ids for \"mana potion\", \"268\" or 268; exact names first, then up to 40 that contain it."
  def item_ids(_, id) when is_integer(id), do: [id]

  def item_ids(lore, query) do
    if query =~ ~r/\A[0-9]+\z/ do
      [String.to_integer(query)]
    else
      wanted = query |> String.downcase() |> String.trim()

      Enum.find_value([wanted, String.replace(wanted, ~r/ies\z/, "y"), String.replace(wanted, ~r/s\z/, "")], fn name ->
        with number when number != nil <- lore.numbers[name], do: lore.named |> elem(number) |> elem(1)
      end) || containing(lore.named, wanted, 0, 40)
    end
  end

  defp containing(named, _, at, left) when at == tuple_size(named) or left <= 0, do: []

  defp containing(named, wanted, at, left) do
    {name, ids} = elem(named, at)

    if String.contains?(name, wanted),
      do: Enum.take(ids, left) ++ containing(named, wanted, at + 1, left - length(ids)),
      else: containing(named, wanted, at + 1, left)
  end

  # ---- people

  @doc "What somebody is and talks about: `%{role: _, keywords: _, shop: _}` or nil."
  def npc(lore, name), do: lore.npcs[name]

  @doc "Who sells an item, cheapest first: `%{npc: _, price: _, sub_type: _}`."
  def sellers(lore, id), do: lore |> traders(id, :buy) |> Enum.sort_by(& &1.price)
  @doc "Who buys an item, best price first."
  def buyers(lore, id), do: lore |> traders(id, :sell) |> Enum.sort_by(& &1.price, :desc)

  defp traders(lore, id, side) do
    for {npc, row} <- Map.get(lore.shops, id, []), price = row[side], price > 0 do
      %{npc: npc, price: price, sub_type: row.sub_type}
    end
  end

  # ---- monsters

  def monster(lore, name), do: lore.monsters[String.downcase(name)]

  @doc "Which monsters carry an item, likeliest first, with the chance in per cent."
  def dropped_by(lore, id) do
    for(
      name <- lore.order,
      monster = lore.monsters[name],
      loot = Enum.find(monster.loot, &(&1.id == id)),
      do: %{monster: monster.name, chance: loot.chance / 1000, exp: monster.exp}
    )
    |> Enum.sort_by(& &1.chance, :desc)
  end

  @doc "Health and damage in one number, to compare a monster with a character."
  def threat(lore, name) do
    case monster(lore, name) do
      %{hostile: true, exp: exp} -> exp
      _ -> 0
    end
  end

  @doc "What it does in a second to somebody next to it who wears nothing, by its attacks."
  def damage(lore, name) do
    case monster(lore, name) do
      %{hostile: true, attacks: [_ | _] = attacks} ->
        Enum.sum_by(attacks, &((&1.low + &1.high) / 2 * &1.chance / 100 / (&1.every / 1000)))

      # Without its attacks: half of its worst every two seconds.
      %{hostile: true, max_hit: hit} ->
        hit / 4

      _ ->
        0
    end
  end

  # ---- spells

  @doc "Spells are cast by saying them, so they are heard like speech."
  def spell?(lore, text) do
    said = String.downcase(text)
    Enum.any?(lore.spells, &(said == &1.words or String.starts_with?(said, &1.words <> " \"")))
  end

  def spells_for(lore, vocation, level) do
    wanted = String.downcase(vocation)
    Enum.filter(lore.spells, &(&1.level <= level and Enum.any?(&1.vocations, fn v -> String.downcase(v) == wanted end)))
  end
end
