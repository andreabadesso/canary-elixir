defmodule Agents.Mcp.Tools.Fighting do
  @moduledoc "Attacking, casting, and how the character looks after itself."
  import Agents.Mcp.{Hands, Play, Schema}
  alias Agents.{Acts, Body, Clock, Guide, Senses}
  alias Agents.Mcp.{Diary, Soul}

  @directions ["north", "east", "south", "west"]
  @stances [{"attack", 1}, {"balanced", 2}, {"defense", 3}]

  def all do
    percent = number(minimum: 1, maximum: 100)

    [
      tool(
        "attack",
        ~s|Attacks a creature in view by name or id ("nearest" picks the closest monster) and, by default, keeps at it until it dies. The character approaches the target on its own.|,
        [
          target: default(reference(), "nearest"),
          until_dead: default(flag(), true),
          timeout: number(minimum: 1, maximum: 120) |> about("seconds") |> default(40)
        ],
        &attack/2
      ),
      tool(
        "cast",
        "Casts a spell by its words. Attack spells hit the current target; some need a direction, so face it with turn.",
        [words: text(maxLength: 120), turn: optional(one_of(@directions))],
        &cast/2
      ),
      tool(
        "fight_mode",
        "Sets the fighting stance. Chase makes the character run after its target. Secure prevents hitting players by accident.",
        [
          stance: @stances |> Enum.map(&elem(&1, 0)) |> one_of() |> default("attack"),
          chase: default(flag(), true),
          secure: default(flag(), true)
        ],
        &fight_mode/2
      ),
      tool(
        "set_reflexes",
        "Tunes what the character does by itself several times per second, without you: healing by spell or potion below a health percentage, drinking mana, eating and hitting back. Sensible defaults are already on; only the fields you give change. Pass reset to go back to defaults.",
        [
          heal:
            [below: about(percent, "health percent"), spell: optional(text()), item: optional(item())]
            |> object()
            |> list()
            |> optional(),
          mana: [below: about(percent, "mana percent"), item: item()] |> object() |> list() |> optional(),
          eat: optional(flag()),
          retaliate: optional(flag()),
          reset: optional(flag())
        ],
        &set_reflexes/2
      )
    ]
  end

  defp attack(play, %{target: target, until_dead: until_dead?, timeout: seconds}) do
    me = me(play)

    enemy =
      if target == "nearest",
        do: List.first(enemies(me)) || refuse("there is no monster in view"),
        else: creature(me, target, ["monster", "player"])

    seq = Soul.read(play.name, & &1.seq)
    ok!(Acts.attack(play.name, enemy["id"]))

    if until_dead? do
      keep_at(play, enemy["id"], Clock.now() + round(seconds * 1000), Clock.now())
      Process.sleep(250)
      result(play, enemy, me["exp"], seq)
    else
      [attacking: enemy["name"]]
    end
  end

  # Until it is dead, out of sight for a moment, or something else matters more.
  defp keep_at(play, id, deadline, seen_at) do
    if Clock.now() < deadline and !over?(play) and Body.state(play.name) do
      Body.next_update(play.name)
      me = Body.state(play.name)
      now = Clock.now()

      cond do
        me && Senses.creature(me, id) ->
          if me["target"] != id, do: Body.order(play.name, "attack", %{creature: id})
          keep_at(play, id, deadline, now)

        now - seen_at > 600 ->
          :ok

        true ->
          keep_at(play, id, deadline, seen_at)
      end
    end
  end

  defp result(play, enemy, before, seq) do
    me = Soul.read(play.name, & &1.body)
    left = Senses.creature(me, enemy["id"])

    [
      target: enemy["name"],
      killed: left == nil and me["exp"] > before,
      healthPercent: left["hp"],
      experience: me["exp"] - before,
      loot: for(%{type: "loot", text: text} <- Soul.read(play.name, &Diary.since(&1, seq)), do: text),
      health: health(me)
    ]
  end

  defp cast(play, %{words: words} = arguments) do
    if side = arguments[:turn], do: order!(play, "turn", %{dir: Enum.find_index(@directions, &(&1 == side))})
    ok!(Acts.act(play.name, "say", %{text: words}, 250))
    me = me(play)
    [cast: words, mana: mana(me), health: health(me)]
  end

  defp fight_mode(play, %{stance: stance, chase: chase?, secure: secure?}) do
    {_, number} = List.keyfind(@stances, stance, 0)
    order!(play, "modes", %{fight: number, chase: chase?, secure: secure?})
    [stance: stance, chase: chase?, secure: secure?]
  end

  defp set_reflexes(play, changes) do
    {reset, changes} = Map.pop(changes, :reset)
    known = fn rule -> if rule[:item], do: Map.put(rule, :item, List.first(Guide.item_ids(rule.item))), else: rule end

    changes =
      Map.new(changes, fn {what, rules} -> {what, if(is_list(rules), do: Enum.map(rules, known), else: rules)} end)

    Body.reflexes(play.name, if(reset, do: %{}, else: Map.merge(me(play)["reflexes"], changes)))
    Agents.Mcp.Tools.Senses.reflexes(me(play))
  end
end
