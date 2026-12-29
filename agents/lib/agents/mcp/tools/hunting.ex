defmodule Agents.Mcp.Tools.Hunting do
  @moduledoc "Companions for hire, and the hunt with them that needs nobody to think."
  import Agents.Mcp.{Hands, Play, Schema}
  alias Agents.Spot
  alias Agents.Hunting.{Parties, Party, Roster}
  alias Agents.Mcp.{Soul, Tools}

  def all do
    [
      Tools.tool(
        "complete_party",
        "Fills your party with companions for the vocations it lacks (knight, druid, paladin, sorcerer), at your level. They follow you anywhere, hold the monsters, heal you and attack by themselves. Call it again to bring back whoever fell behind.",
        [action: default(one_of(["complete", "dismiss", "status"]), "complete")],
        &complete/2
      ),
      Tools.tool(
        "party_hunt",
        ~s|Autopilot: your character and its companions hunt together around a place, by themselves and without costing you anything, until a level is reached. It walks there first, stays on that floor, heals, casts and keeps the party together. complete_party comes first. "status" shows how it is going; compare experiencePerHour between places.|,
        [
          action: default(one_of(["start", "stop", "status"]), "status"),
          at:
            [x: whole(), y: whole(), z: whole()] |> object() |> optional("center of the hunt; default: where you stand"),
          radius: default(whole(minimum: 6, maximum: 30), 20),
          until_level: optional(whole(minimum: 9, maximum: 600))
        ],
        &hunt/2
      )
    ]
  end

  # ---- companions

  defp complete(who, %{action: action}) do
    name = leader(who)

    case action do
      "status" -> report(name)
      "dismiss" -> [dismissed: Parties.dismiss(name)]
      "complete" -> [arrived: come(me(%{name: name}), name)]
    end
  end

  defp come(me, name) do
    role = Roster.role(me["vocation"]) || refuse("choose a vocation first")

    others =
      for %{"party" => true} = one <- me["creatures"],
          do: %{name: one["name"], role: Roster.role(one["vocation"] || "")}

    leader = %{id: me["id"], name: name, role: role, level: me["level"]}

    case Parties.complete(leader, Spot.at(me["pos"]), others) do
      {:error, :busy} -> refuse("A party já está a caminho.")
      answer -> ok!(answer)
    end
  end

  # ---- the autopilot

  defp hunt(who, %{action: action} = arguments) do
    name = leader(who)

    case action do
      "start" ->
        start(name, arguments)

      "stop" ->
        Parties.hand_over(name)
        report(name)

      "status" ->
        report(name)
    end
  end

  defp start(name, arguments) do
    me = me(%{name: name})
    at = if arguments[:at], do: spot(arguments.at), else: Spot.at(me["pos"])
    until_level = arguments[:until_level] || me["level"] + 10

    case Parties.drive(name, at, until_level, arguments.radius) do
      {:ok, monsters} ->
        # From now on somebody else walks it.
        Tools.Routines.stop_all(name)
        Soul.stop_walk(name)
        [hunting: monsters, around: Spot.json(at), untilLevel: until_level]

      {:error, reason} ->
        refuse(why(reason, at))
    end
  end

  defp why(:no_party, _), do: "complete the party first: nobody hunts alone on autopilot"
  defp why(:no_monsters, _), do: "no monsters live within reach of that place on that floor"

  defp why(:no_way, {x, y, z}) do
    "there is no known way from here to #{x},#{y},#{z}: it may be behind a quest door, a house or a wall. Choose another place, or get there first"
  end

  defp why(:gone, _), do: "the character left the world"
  defp why(reason, _) when is_binary(reason), do: reason
  # The party says in the log what became of it.
  defp why(_, _), do: "something broke on the server side"

  # ---- both

  defp leader(who) do
    name = current(who)
    if Process.whereis(Parties), do: name, else: refuse("companions are not available here")
  end

  defp report(name) do
    party = Parties.party(name)
    report = party && ended(fn -> Party.report(party) end)
    Map.to_list(report || %{party: "no companions"})
  end

  # It may go home while it is asked.
  defp ended(ask) do
    ask.()
  catch
    :exit, _ -> nil
  end
end
