defmodule Agents.Mcp.Tools.People do
  @moduledoc "Trading with other players, parties, who is there, and the dialogs the game opens."
  import Agents.Mcp.{Hands, Play, Schema}
  alias Agents.{Acts, Link, Senses, Spot}
  alias Agents.Mcp.Soul

  def all do
    [
      tool(
        "trade_with_player",
        "Offers an item to a player standing next to you. They must offer something back, then both accept. Answer their offers with this too.",
        [player: text(), item: item()],
        &trade/2
      ),
      tool(
        "answer_trade",
        "Accepts or cancels the open trade with a player. Check what you receive first.",
        [accept: flag()],
        &answer_trade/2
      ),
      tool(
        "party",
        "Hunts together: invite a player in view, join someone who invited you, share experience, leave, or see the party.",
        [
          action: default(one_of(["status", "invite", "join", "share", "leave"]), "status"),
          player: optional(text())
        ],
        &party/2
      ),
      tool(
        "who_is_online",
        "Players in the world, with level and whether an agent plays them.",
        [],
        [read_only: true],
        &online/2
      ),
      tool(
        "answer_window",
        "Presses a button in a dialog window the game opened.",
        [button: whole(), choice: optional(whole())],
        &answer_window/2
      )
    ]
  end

  defp trade(play, %{player: player, item: item}) do
    me = me(play)
    partner = creature(me, player, ["player"])
    there = fn -> with %{} = one <- Senses.creature(me(play), partner["id"]), do: Spot.at(one) end
    if away(me, partner) > 1, do: walk!(play, there, reach: 1)
    ok!(Acts.act(play.name, "trade", %{item: %{id: carried!(play, item)}, partner: partner["id"]}, 500))
    [trade: Soul.read(play.name, & &1.trade) || "waiting for their offer"]
  end

  defp answer_trade(play, %{accept: accept?}) do
    open = Soul.read(play.name, & &1.trade)
    heard = ok!(Acts.act(play.name, if(accept?, do: "acceptTrade", else: "closeTrade"), %{}, 700))
    [trade: open, heard: heard]
  end

  defp party(play, %{action: action} = arguments) do
    if action != "status" do
      target =
        if action in ["invite", "join"],
          do: creature(me(play), arguments[:player] || refuse("say which player"), ["player"])["id"]

      order = %{action: action, active: true}
      ok!(Acts.act(play.name, "party", if(target, do: Map.put(order, :target, target), else: order), 400))
    end

    order!(play, "party", %{action: "status"})
  end

  defp online(_, _), do: ok!(Link.order("online"))

  defp answer_window(play, arguments) do
    window = Soul.write(play.name, &{&1.modal, %{&1 | modal: nil}}) || refuse("no dialog window is open")
    heard = ok!(Acts.act(play.name, "modal", Map.put(arguments, :window, window[:id]), 500))
    [answered: window[:title], heard: heard]
  end
end
