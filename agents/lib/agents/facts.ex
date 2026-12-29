defmodule Agents.Facts do
  @moduledoc """
  What holds in this very world, whatever a wiki says, in words for a Portuguese reader:
  the same lines as `Sage.facts` in gateway/src/wiki/sage.ts.
  """
  alias Agents.Guide
  alias Agents.Mcp.Text
  alias Atlas.Lore

  @most 5
  @sides %{
    "north" => "ao norte",
    "south" => "ao sul",
    "east" => "a leste",
    "west" => "a oeste",
    "northeast" => "a nordeste",
    "northwest" => "a noroeste",
    "southeast" => "a sudeste",
    "southwest" => "a sudoeste"
  }

  @doc "A line for each monster, person or item among the names, as seen from a place."
  def about(names, near) do
    names
    |> Stream.map(&(&1 |> String.downcase() |> String.trim()))
    |> Stream.uniq()
    |> Stream.flat_map(&List.wrap(monster(&1, near) || person(&1, near) || item(&1, near)))
    |> Enum.take(@most)
  end

  @doc "What a monster resists, less than nothing being what hurts it, in the order it was written."
  def elements(monster), do: for(element <- monster.element_order, do: {element, monster.elements[element]})

  defp monster(name, near) do
    if monster = Lore.monster(lore(), name) do
      {weak, strong} =
        for({_, percent} = one <- elements(monster), percent != 0, do: one) |> Enum.split_with(&(elem(&1, 1) < 0))

      spots = for spot <- monster.name |> Guide.grounds(near) |> Enum.take(3), do: where(spot.at)

      "#{monster.name}: #{monster.hp} de vida, #{monster.exp} de experiência base. " <>
        "Fraco contra (dano a mais): #{percents(weak)}. Resiste a: #{percents(strong)}. " <>
        "Nasce em: #{joined(spots, "; ", "lugar nenhum por aqui")}."
    end
  end

  defp percents(elements) do
    elements
    |> Enum.sort_by(&abs(elem(&1, 1)), :desc)
    |> Enum.map(fn {element, percent} -> "#{element} #{Text.encode(abs(percent))}%" end)
    |> joined(", ", "nada")
  end

  defp person(name, near) do
    if person = Enum.find(Guide.people(name, near), &(String.downcase(&1.name) == name)) do
      "NPC #{person.name}: está #{if person.name == "Rashid", do: "HOJE "}#{where(person.at)}."
    end
  end

  defp item(name, near) do
    lore = lore()

    with id when id != nil <- Enum.find(ids(name), &(String.downcase(Lore.item_name(lore, &1)) == name)) do
      sold = lore |> Lore.sellers(id) |> traders(near, & &1.spot.distance)
      # The best price to sell for, the nearest shop to buy from.
      bought = lore |> Lore.buyers(id) |> traders(near, &{-&1.price, &1.spot.distance})
      drops = for one <- lore |> Lore.dropped_by(id) |> Enum.take(8), do: "#{one.monster} #{Text.encode(one.chance)}%"

      if sold != [] or bought != [] or drops != [] do
        parts = [
          if(sold == [],
            do: "nenhum NPC daqui vende isso ao jogador",
            else: "o jogador pode COMPRAR de: #{Enum.join(sold, " / ")}"
          ),
          if(bought != [], do: "o jogador pode VENDER para: #{Enum.join(bought, " / ")}"),
          if(drops != [], do: "cai de: #{Enum.join(drops, ", ")}")
        ]

        "#{Lore.item_name(lore, id)}: #{parts |> Enum.filter(& &1) |> Enum.join("; ")}."
      end
    end
  end

  defp ids(""), do: []
  defp ids(name), do: Guide.item_ids(name)

  defp traders(traders, near, order) do
    for(
      trader <- traders,
      spot = Enum.find(Guide.people(trader.npc, near), &(&1.name == trader.npc)),
      do: Map.put(trader, :spot, spot)
    )
    |> Enum.sort_by(order)
    |> Enum.take(4)
    |> Enum.map(fn %{npc: npc, price: price, spot: spot} ->
      today = if npc == "Rashid", do: " (só hoje: ele muda de cidade todo dia)"
      "#{npc} por #{price} gold, #{where(spot.at)}#{today}"
    end)
  end

  defp joined([], _, nothing), do: nothing
  defp joined(list, glue, _), do: Enum.join(list, glue)

  defp where(at), do: at |> Guide.describe() |> in_portuguese()

  @doc ~S|"44 tiles east of Rathleton, 1 floor up" as people here would say it.|
  def in_portuguese(place) do
    place
    |> String.replace(~r/\Acentral /, "no centro de ")
    |> replace(~r/(\d+) tiles (\w+) of /, fn _, far, side -> "#{far} quadrados #{@sides[side] || side} de " end)
    |> replace(~r/(\d+) floors? (up|underground)/, fn _, count, way ->
      "#{count} andar#{if count != "1", do: "es"} #{if way == "up", do: "acima", else: "abaixo"} do chão"
    end)
  end

  defp replace(text, pattern, with), do: Regex.replace(pattern, text, with, global: false)

  defp lore, do: Atlas.shared().lore
end
