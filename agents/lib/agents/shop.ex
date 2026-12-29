defmodule Agents.Shop do
  @moduledoc "Trade with the merchants of the game: goes there, asks for the shop, sells and buys."
  alias Agents.{Acts, Body, Guide, Spot, Walk}

  @batch 100

  @doc "Sells all it has of each of these items, by name: `:ok` or `{:error, reason}`."
  def sell(name, npc, items) do
    with {:ok, offers} <- open(name, npc) do
      # Things of one name may have several numbers, such as empty flasks, each with its offer.
      for item <- items,
          offer <- offers(name, offers, item, :sell),
          do: deal(name, "sell", offer, Acts.count(Body.see(name), offer.id))

      :ok
    end
  end

  @doc "Buys as many of an item as wanted, or as fit."
  def buy(name, npc, item, count) do
    with {:ok, offers} <- open(name, npc) do
      case offers(name, offers, item, :buy) do
        [] -> {:error, "#{npc} does not sell #{item}"}
        [offer | _] -> deal(name, "buy", offer, count)
      end
    end
  end

  defp open(name, npc) do
    with :ok <- approach(name, npc),
         {:ok, merchant} <- in_view(name, npc) do
      Body.order(name, "closeShop")
      Body.forget_shop(name)
      Acts.converse(name, ["hi", "trade"], merchant["name"])
      Body.look_in_bags(name)
      offers(name, npc, 10)
    end
  end

  defp offers(_, npc, 0), do: {:error, "#{npc} shows no offers"}

  defp offers(name, npc, patience) do
    with nil <- Body.shop(name) do
      Process.sleep(150)
      offers(name, npc, patience - 1)
    else
      offers -> {:ok, offers}
    end
  end

  # Two steps away is close enough to talk; across a counter it may take three.
  defp approach(name, npc) do
    # Of the merchant before this one.
    Process.delete({__MODULE__, :settled})
    me = Body.see(name)

    with {:ok, merchant} <- in_view(name, npc), true <- Spot.distance(Spot.at(merchant), Spot.at(me["pos"])) <= 3 do
      :ok
    else
      _ ->
        with {:error, reason} when reason in [:no_way, :blocked] <- Walk.to(name, spot(name, npc), reach: 2),
             do: Walk.to(name, spot(name, npc), reach: 3)
    end
  end

  # The merchant once in view; before that, the usual place.
  defp spot(name, npc) do
    usual = npc |> Guide.people(Spot.at(Body.see(name)["pos"])) |> named(npc, & &1.name)

    fn ->
      case in_view(name, npc) do
        {:ok, merchant} -> settled(Spot.at(merchant))
        _ -> Process.get({__MODULE__, :settled}) || usual[:at]
      end
    end
  end

  # Small strolls do not matter: the plan holds unless the merchant really moved.
  defp settled(at) do
    before = Process.get({__MODULE__, :settled})

    if before && Spot.distance(before, at) <= 1 do
      before
    else
      Process.put({__MODULE__, :settled}, at)
      at
    end
  end

  defp in_view(name, npc) do
    me = Body.see(name)
    wanted = String.downcase(npc)
    called = for %{"kind" => "npc"} = one <- me["creatures"], String.downcase(one["name"]) =~ wanted, do: one

    case named(called, npc, & &1["name"]) do
      nil -> {:error, "#{npc} is not here"}
      merchant -> if namesake?(merchant["name"], npc, me), do: {:error, "#{npc} is not here"}, else: {:ok, merchant}
    end
  end

  # Part of a name will do, but Galuna is not Luna where there is a Luna.
  defp named(people, npc, name_of),
    do: Enum.find(people, List.first(people), &(String.downcase(name_of.(&1)) == String.downcase(npc)))

  defp namesake?(name, npc, me) do
    exactly? = &(String.downcase(&1) == String.downcase(npc))
    not exactly?.(name) and npc |> Guide.people(Spot.at(me["pos"])) |> Enum.any?(&exactly?.(&1.name))
  end

  # What fits, those of this very name first.
  defp offers(name, offers, item, side) do
    # What cannot be sold or bought has no price, or the highest number there is.
    offers = Enum.filter(offers, &(&1[side] > 0 and &1[side] < 0xFFFFFFFF))
    ids = Guide.item_ids(item)
    me = Body.see(name)

    offers
    |> Enum.filter(&(String.downcase(&1.name) == item or &1.id in ids))
    |> Enum.filter(&(side == :buy or Acts.count(me, &1.id) > 0))
    |> Enum.sort_by(&(String.downcase(&1.name) != item))
    |> Enum.uniq_by(& &1.id)
  end

  # The game does not always say why a deal fell through, so count.
  defp deal(name, side, offer, wanted, batch \\ @batch)
  defp deal(_, _, _, wanted, _) when wanted <= 0, do: :ok

  defp deal(name, side, offer, wanted, batch) do
    count = min(wanted, batch)
    before = Acts.count(Body.see(name), offer.id)

    with {:ok, _} <- Acts.act(name, side, %{id: offer.id, subType: offer.sub_type, count: count}, 1_050) do
      cond do
        Acts.count(Body.look_in_bags(name), offer.id) != before -> deal(name, side, offer, wanted - count, batch)
        side == "sell" or count == 1 -> {:error, "no deal over #{offer.name}"}
        # Too heavy or too expensive at once: take what fits.
        true -> deal(name, side, offer, wanted, div(count, 2))
      end
    end
  end
end
