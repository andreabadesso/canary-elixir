defmodule Agents.Mcp.Tools.Items do
  @moduledoc "Using, moving and picking up things."
  import Agents.Mcp.{Hands, Play, Schema}
  alias Agents.{Acts, Body, Guide, Spot, Walk}
  alias Agents.Mcp.{Diary, Soul}
  alias Atlas.Lore

  @slots ~w(bag head necklace backpack armor right_hand left_hand legs feet ring ammo)

  def all do
    [
      tool(
        "use_item",
        ~s|Uses an item: eats food, opens a container or door, pulls a lever, climbs a ladder (walk_to a place on another floor also does it by itself), reads a book, drinks a potion, shoots a rune. Name a carried item, or give x, y, z for something on the map. "on" picks what it is used on: "self", a creature name or a position.|,
        [item: optional(item())] ++
          place() ++
          [
            window: optional(whole(), "open container window to take the item from"),
            index: optional(whole()),
            on:
              [exactly("self"), text(), object(x: whole(), y: whole(), z: whole(), id: optional(whole()))]
              |> either()
              |> optional()
          ],
        &use_item/2
      ),
      tool(
        "move_item",
        ~s|Moves an item: equip it (to_slot), put it in the bag (to_slot "bag"), drop or throw it on the map (to_x, to_y, to_z), or put it into an open container (to_window), such as a depot. The source is a carried item name, an open window or a map position.|,
        [item: optional(item())] ++
          place() ++
          [
            window: optional(whole()),
            index: optional(whole()),
            slot: optional(text(), "equipment slot to take from"),
            count: optional(whole(minimum: 1, maximum: 100)),
            to_slot: optional(one_of(@slots)),
            to_window: optional(whole()),
            to_x: optional(whole()),
            to_y: optional(whole()),
            to_z: optional(whole())
          ],
        &move_item/2
      ),
      tool(
        "loot_corpse",
        "Walks to a corpse and takes everything worth taking. Kills are looted automatically; use this for what was left behind.",
        [x: whole(), y: whole(), z: whole()],
        &loot/2
      )
    ]
  end

  # ---- using

  defp use_item(play, arguments) do
    climb(play, arguments, spot(arguments)) || use_thing(play, arguments)
  end

  defp use_thing(play, arguments) do
    source = source(play, arguments, "say which item: a name, a position or a window")
    potion? = source[:id] != nil and Lore.item_name(Atlas.shared().lore, source.id) =~ ~r/potion/i

    heard =
      case arguments[:on] || (potion? && "self") do
        nothing when nothing in [nil, false] ->
          Acts.act(play.name, "use", %{item: source}, 500)

        on ->
          target =
            case on do
              "self" -> %{self: true}
              name when is_binary(name) -> %{creature: creature(me(play), name)["id"]}
              place -> place
            end

          Acts.act(play.name, "useOn", %{item: source, target: target}, 500)
      end

    heard = ok!(heard)
    windows = order!(play, "windows")
    [used: true, heard: heard, position: me(play)["pos"], openWindows: Enum.reject(windows, & &1["mine"])]
  end

  # Where the thing is, for the world: next to it, if it lies on the map.
  defp source(play, arguments, otherwise) do
    at = spot(arguments)

    cond do
      window = arguments[:window] ->
        %{window: window, index: arguments[:index] || 0}

      slot = arguments[:slot] ->
        %{slot: slot}

      at ->
        beside!(play, at)

        case arguments[:item] && Guide.item_ids(arguments.item) do
          [id] -> Map.put(Spot.json(at), :id, id)
          _ -> Spot.json(at)
        end

      item = arguments[:item] ->
        %{id: carried!(play, item)}

      true ->
        refuse(otherwise)
    end
  end

  # Ladders, grates, rope spots and holes. Named by position alone, the world would take
  # whatever lies on top, and loot covers them all the time.
  defp climb(play, arguments, at) do
    tools = if arguments[:item], do: Guide.item_ids(arguments.item), else: []

    spot =
      case arguments[:on] do
        nil -> at
        %{x: x, y: y, z: z} -> {x, y, z}
        _ -> nil
      end

    link = spot && Atlas.link(Atlas.shared(), spot)

    meant? =
      arguments[:item] == nil or Enum.any?(tools, &(&1 in ropes() or &1 in shovels())) or
        (link && link.item in tools)

    if link && meant? && arguments[:window] == nil, do: climb(play, link)
  end

  defp climb(play, link) do
    case link.kind do
      :step ->
        refuse(
          "those are stairs or a hole: nothing to use, walk_to #{written(link.at)} takes you to floor #{elem(link.to, 2)}"
        )

      :rope ->
        carries_one?(Body.look_in_bags(play.name), ropes()) ||
          refuse("that spot needs a rope and you carry none: walk_to knows other ways out")

        up_or_down(play, link)

      :shovel ->
        carries_one?(Body.look_in_bags(play.name), shovels()) ||
          refuse("that spot needs a shovel and you carry none: walk_to knows other ways down")

        up_or_down(play, link)

      kind when kind in [:ladder, :grate] ->
        up_or_down(play, link)

      _ ->
        nil
    end
  end

  defp up_or_down(play, link) do
    beside!(play, link.at)
    from = me(play)["pos"]

    unless Walk.take(link, play.name) do
      refuse(
        "the #{link.kind} at #{written(link.at)} did not take you anywhere, you are still on floor #{from["z"]}: try again, or walk_to a place on the other floor"
      )
    end

    at = me(play)["pos"]
    [used: true, changedFloor: from["z"] != at["z"], from: from, position: at, where: Guide.describe(Spot.at(at))]
  end

  # ---- moving

  defp move_item(play, arguments) do
    source = source(play, arguments, "say which item to move")
    to = spot(arguments, [:to_x, :to_y, :to_z])

    to =
      cond do
        slot = arguments[:to_slot] -> %{slot: slot}
        window = arguments[:to_window] -> %{window: window}
        to -> Spot.json(to)
        true -> refuse("say where to: to_slot, to_window, or to_x, to_y and to_z")
      end

    order = %{item: source, to: to}
    order = if count = arguments[:count], do: Map.put(order, :count, count), else: order
    before = order!(play, "inventory")["equipment"]
    heard = ok!(Acts.act(play.name, "move", order, 450))

    if arguments[:to_slot] && order!(play, "inventory")["equipment"] == before do
      refuse(
        ~s|the item stayed where it was: it does not fit "#{arguments.to_slot}" now. Arrows and bolts need a quiver worn in right_hand; a two-handed weapon needs both hands free|
      )
    end

    me = Body.look_in_bags(play.name)
    [moved: true, heard: heard, freeCapacity: me["cap"]]
  end

  defp loot(play, arguments) do
    at = spot(arguments)
    beside!(play, at)
    seq = Soul.read(play.name, & &1.seq)
    result = order!(play, "loot", Spot.json(at))
    Process.sleep(600)
    heard = Soul.read(play.name, &Diary.since(&1, seq))
    result = if is_map(result), do: Map.to_list(result), else: []
    result ++ [heard: for(%{type: type, text: text} <- heard, type in ["message", "refused", "loot"], do: text)]
  end
end
