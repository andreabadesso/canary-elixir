defmodule Agents.Mcp.Tools.Senses do
  @moduledoc "What a character sees, is and carries."
  import Agents.Mcp.{Hands, Play, Schema}
  alias Agents.{Guide, Reflexes, Spot}
  alias Agents.Mcp.{Diary, Soul}
  alias Atlas.Lore

  @legend "@ you, P player, N npc, M monster, # blocked, . floor, + door, ~ danger, < up, > down, O portal; north is up, one character per tile"

  def all do
    [
      tool(
        "look_around",
        "What the character sees right now: vitals, creatures, items on the ground, doors, stairs and a small map. Start here.",
        [map: flag() |> about("include the character map") |> default(true)],
        [read_only: true],
        &look_around/2
      ),
      tool(
        "character_sheet",
        "Skills, experience to the next level, known spells, quest log and what reflexes are active.",
        [quests: flag() |> about("include the quest log") |> default(false)],
        [read_only: true],
        &sheet/2
      ),
      tool(
        "inventory",
        "Everything the character wears and carries, plus containers open nearby.",
        [],
        [read_only: true],
        &inventory/2
      ),
      tool(
        "examine",
        "Looks at a creature, a carried item or something on the ground and returns the game's description.",
        [creature: optional(reference()), item: optional(item())] ++ place(),
        [read_only: true],
        &examine/2
      )
    ]
  end

  def look_around(play, arguments) do
    things = order!(play, "scan")["items"] || []
    windows = order!(play, "windows")
    me = me(play)
    {rows, exits} = draw(me)

    [
      you: vitals(play.name, me),
      creatures: me["creatures"] |> Enum.map(&told(me, &1)) |> Enum.sort_by(& &1[:distance]),
      items: things |> Enum.filter(&worth_telling?/1) |> Enum.take(40) |> Enum.map(&thing(&1, me["pos"]["z"])),
      exits: Enum.take(exits, 12),
      openWindows: windows
    ] ++ if(arguments.map, do: [map: rows, legend: @legend], else: [])
  end

  # The map around it, north up, and the ways out that are on it.
  defp draw(me) do
    atlas = Atlas.shared()
    {x, y, z} = Spot.at(me["pos"])
    # Of two on one tile the first one counts.
    creatures = me["creatures"] |> Enum.reverse() |> Map.new(&{Spot.at(&1), &1["kind"]})

    tiles =
      for dy <- -6..6 do
        for dx <- -8..8 do
          at = {x + dx, y + dy, z}
          link = Atlas.link(atlas, at)
          {if({dx, dy} == {0, 0}, do: "@", else: mark(creatures[at], link, at, atlas)), link}
        end
      end

    exits = for row <- tiles, {_, link} <- row, link != nil, link.kind != :npc, do: exit_told(link)
    {for(row <- tiles, do: Enum.map_join(row, &elem(&1, 0))), exits}
  end

  defp mark("player", _, _, _), do: "P"
  defp mark("npc", _, _, _), do: "N"
  defp mark("monster", _, _, _), do: "M"
  defp mark(_, nil, at, atlas), do: elem({"#", ".", "+", "~"}, cell(Atlas.cell(atlas, at)))

  defp mark(_, link, {_, _, z}, _) do
    case link.to do
      {_, _, to} when to > z -> ">"
      {_, _, to} when to < z -> "<"
      _ -> "O"
    end
  end

  defp cell(kind), do: Enum.find_index([:blocked, :walkable, :door, :avoid], &(&1 == kind))

  defp exit_told(link) do
    kind =
      cond do
        link.kind != :step -> link.kind
        elem(link.to, 2) > elem(link.at, 2) -> "stairs down"
        true -> "stairs up"
      end

    [kind: kind, at: Spot.json(link.at), leadsTo: Spot.json(link.to)]
  end

  defp worth_telling?(thing), do: thing["pickup"] || thing["corpse"] || thing["container"] || thing["field"]

  defp thing(thing, z) do
    kind = Enum.find(["corpse", "container", "field"], &thing[&1])

    [
      id: thing["id"],
      name: thing["name"],
      count: if(thing["count"] > 1, do: thing["count"]),
      at: [x: thing["x"], y: thing["y"], z: z],
      kind: kind
    ]
  end

  defp told(me, one) do
    facts = one["kind"] == "monster" && Lore.monster(Atlas.shared().lore, one["name"])

    [
      id: one["id"],
      name: one["name"],
      kind: one["kind"],
      at: [x: one["x"], y: one["y"], z: one["z"]],
      distance: away(me, one),
      healthPercent: one["hp"]
    ] ++
      if(one["kind"] == "player",
        do: [level: one["level"], vocation: one["vocation"], agent: one["agent"] || false, party: one["party"] || false],
        else: []
      ) ++
      if(facts, do: [exp: facts.exp, maxHealth: facts.hp], else: []) ++ [summonOf: one["master"]]
  end

  defp vitals(name, me) do
    target = Enum.find(me["creatures"], &(&1["id"] == me["target"]))

    [
      name: name,
      level: me["level"],
      vocation: me["vocation"],
      health: health(me),
      mana: mana(me),
      position: me["pos"],
      where: Guide.describe(Spot.at(me["pos"])),
      gold: me["gold"],
      bank: me["bank"],
      freeCapacity: me["cap"],
      protectionZone: me["pz"],
      conditions: me["conditions"],
      target: target["name"],
      ownerWatching: me["client"]
    ]
  end

  defp sheet(play, arguments) do
    skills = order!(play, "skills")
    spells = order!(play, "spells")
    quests = if arguments.quests, do: order!(play, "quests")
    me = me(play)
    known = Enum.reject(spells, &(&1["level"] > me["level"] + 8 or String.starts_with?(&1["name"], "House")))

    vitals(play.name, me) ++
      Map.to_list(skills) ++
      [spells: known, reflexes: reflexes(me), session: Soul.read(play.name, &Diary.session/1), quests: quests]
  end

  @doc "What the character does by itself, as the tools tell it."
  def reflexes(me) do
    rules = Reflexes.rules(me)
    told = fn rule -> [below: rule.below, spell: rule[:spell], item: rule[:item]] end
    [heal: Enum.map(rules.heal, told), mana: Enum.map(rules.mana, told), eat: rules.eat, retaliate: rules.retaliate]
  end

  defp inventory(play, _) do
    inventory = order!(play, "inventory")
    windows = order!(play, "windows")
    for(name <- ["equipment", "gold", "bank", "cap"], do: {name, inventory[name]}) ++ [openWindows: windows]
  end

  defp examine(play, arguments) do
    seq = Soul.read(play.name, & &1.seq)
    at = spot(arguments)

    target =
      cond do
        wanted = arguments[:creature] -> %{creature: creature(me(play), wanted)["id"]}
        at -> Spot.json(at)
        item = arguments[:item] -> %{id: carried!(play, item)}
        true -> refuse("say what to look at: a creature, an item or a position")
      end

    order!(play, "look", %{target: target})
    seen = Soul.wait(play.name, seq, 1_500, &(&1.type in ["look", "refused"]))
    [description: if(seen, do: seen.text, else: "nothing special")]
  end
end
