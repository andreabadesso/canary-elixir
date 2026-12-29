defmodule Agents.Mcp.Tools.Trade do
  @moduledoc """
  Merchants and bankers. `Agents.Shop` buys what a player of the service needs; an agent
  wants to hear what was offered, what each deal came to and why one fell through.
  """
  import Agents.Mcp.{Hands, Play, Schema}
  alias Agents.{Acts, Body, Guide, Spot}
  alias Agents.Mcp.{Refused, Tools}

  @batch 100
  # What cannot be bought or sold has no price, or this one.
  @no_price 0xFFFFFFFF
  @near_bankers 4

  def all do
    wares = fn count -> [item: item(), count: count] |> object() |> list() |> default([]) end

    [
      tool(
        "shop",
        "Trades with an NPC: walks there, opens the shop, sells and buys, and reports the result. With nothing to buy or sell it lists the offers. Sales happen first so they can pay for purchases. Gold in the bank is used too.",
        [
          npc: text(),
          sell: wares.(optional(whole(minimum: 1), "default: all")),
          buy: wares.(default(whole(minimum: 1), 1)),
          filter: optional(text(), "only list offers containing this text")
        ],
        &shop/2
      ),
      tool(
        "bank",
        "Uses the bank through the nearest banker, walking there first. Bank money is safe when you die and can be sent to other players.",
        [
          action: one_of(["balance", "deposit_all", "withdraw", "transfer"]),
          amount: optional(whole(minimum: 1)),
          to: optional(text(), "receiver of a transfer")
        ],
        &bank/2
      )
    ]
  end

  # ---- shops

  defp shop(play, %{npc: npc} = arguments) do
    there = npc_in_view(me(play), npc)
    if !there or away(me(play), there) > 3, do: walk_up!(play, npc)
    %{"name" => name} = npc_in_view(me(play), npc) || refuse("#{npc} is not here")
    Body.order(play.name, "closeShop")
    Body.forget_shop(play.name)
    conversation = converse(play, ["hi", "trade"], name)

    case offers(play, 10) do
      nil -> [npc: name, shopOpened: false, conversation: conversation]
      offers -> trade(play, name, offers, arguments)
    end
  end

  defp offers(_, 0), do: nil

  defp offers(play, patience) do
    with nil <- Body.shop(play.name) do
      Process.sleep(150)
      offers(play, patience - 1)
    end
  end

  defp trade(play, npc, offers, %{sell: sell, buy: buy} = arguments) do
    before = wealth(Body.look_in_bags(play.name))
    sold = for row <- sell, do: deal(play, npc, offers, :sell, row)
    bought = for row <- buy, do: deal(play, npc, offers, :buy, row)
    Body.look_in_bags(play.name)
    Body.next_update(play.name)
    me = me(play)

    result =
      if sell == [] and buy == [],
        do: [offers: offers |> listed(arguments[:filter]) |> Enum.take(80) |> Enum.map(&offer_told/1)],
        else: [report: sold ++ bought, balance: wealth(me) - before]

    [npc: npc] ++ result ++ [gold: me["gold"], bank: me["bank"], freeCapacity: me["cap"]]
  end

  defp wealth(me), do: me["gold"] + me["bank"]

  defp listed(offers, filter) do
    wanted = String.downcase(filter || "")
    offers |> Enum.sort_by(&{&1.name, &1.id}) |> Enum.filter(&String.contains?(String.downcase(&1.name), wanted))
  end

  defp offer_told(offer) do
    [item: offer.name, id: offer.id, costs: if(offer.buy > 0, do: offer.buy), pays: if(offer.sell > 0, do: offer.sell)]
  end

  # One line of the report.
  defp deal(play, npc, offers, side, %{item: item} = row) do
    carried = &Acts.count(me(play), &1)

    case offer(offers, side, item, carried) do
      nil ->
        "#{npc} does not #{if side == :buy, do: "sell", else: "buy"} #{item}"

      offer ->
        before = carried.(offer.id)
        wanted = row[:count] || before

        if wanted == 0 do
          "you have no #{offer.name}"
        else
          with :ok <- pass(play, side, offer, wanted, @batch) do
            # The game does not always say why a deal fell through, so count.
            moved = abs(carried.(offer.id) - before)
            outcome(side, offer, moved, wanted)
          else
            {:error, reason} -> "#{side} #{offer.name}: #{reason}"
          end
        end
    end
  end

  defp offer(offers, side, item, carried) do
    offers = Enum.filter(offers, &(&1[side] > 0 and &1[side] < @no_price))
    name = item |> to_string() |> String.downcase()
    ids = Guide.item_ids(item)

    Enum.find(offers, &(String.downcase(&1.name) == name)) ||
      Enum.find(offers, &(&1.id in ids and (side == :buy or carried.(&1.id) > 0)))
  end

  defp pass(_, _, _, left, _) when left <= 0, do: :ok

  defp pass(play, side, offer, left, batch) do
    count = min(left, batch)
    before = Acts.count(me(play), offer.id)
    order = %{id: offer.id, subType: offer.sub_type, count: count}

    with {:ok, _} <- Acts.act(play.name, to_string(side), order, 1_050) do
      cond do
        Acts.count(Body.look_in_bags(play.name), offer.id) != before -> pass(play, side, offer, left - count, batch)
        side == :sell or count == 1 -> :ok
        # Too heavy or too expensive at once: take what fits.
        true -> pass(play, side, offer, left, div(count, 2))
      end
    end
  end

  defp outcome(:buy, offer, 0, _),
    do: "no #{offer.name} arrived: the bag may be full, or money or capacity is short"

  defp outcome(:sell, offer, 0, _), do: "#{offer.name} was not sold"

  defp outcome(side, offer, moved, wanted) do
    did = if side == :buy, do: "bought", else: "sold"
    "#{did} #{moved} #{offer.name} for #{moved * offer[side]} gold#{if moved < wanted, do: " (wanted #{wanted})"}"
  end

  # ---- the bank

  defp bank(play, %{action: action} = arguments) do
    bankers = "banker" |> Tools.Knowledge.with_role(Spot.at(me(play)["pos"])) |> Enum.take(@near_bankers)

    lines =
      case arguments do
        _ when bankers == [] -> refuse("no banker is known")
        %{action: "balance"} -> ["balance"]
        %{action: "deposit_all"} -> ["deposit all", "yes"]
        %{amount: amount, action: "withdraw"} -> ["withdraw #{amount}", "yes"]
        %{amount: amount, to: to} when to != "" -> ["transfer #{amount} to #{to}", "yes"]
        %{amount: _} -> refuse("say who receives the transfer")
        _ -> refuse("say how much")
      end

    ask(play, bankers, lines, action)
  end

  # The nearest first: a banker may stand somewhere nobody can walk to.
  defp ask(play, [banker | others], lines, action) do
    talk = Tools.Talking.talk(play, %{npc: banker.name, lines: lines, greet: true})
    Body.next_update(play.name)
    me = me(play)
    talk ++ [gold: me["gold"], bank: me["bank"]]
  rescue
    refused in Refused ->
      if others == [] or over?(play), do: reraise(refused, __STACKTRACE__), else: ask(play, others, lines, action)
  end
end
