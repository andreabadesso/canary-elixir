defmodule Agents.Mcp.Tools.Routines do
  @moduledoc "Programs that play the character while its agent is not thinking."
  import Agents.Mcp.{Play, Schema}
  alias Agents.{Acts, Body}
  alias Agents.Mcp.{Routines, Sandbox, Soul, Tools}
  alias Agents.Mcp.Tools.Being

  # As the gateway says it, word for word (test/mcp/spoken.json).
  @guide """
  A routine is the body of an async JavaScript function running in a sandbox (no network, files or imports). Anything it awaits lets the world move on; a stretch of more than 300 ms without awaiting is aborted.

  Available:
    params                      the object given to start_routine
    bot.state                   fresh snapshot: name, level, hp, maxHp, mana, maxMana, cap, gold, bank, pos {x,y,z}, target, walking, pz, conditions, where, items {"health potion": 5}, creatures [{id, name, kind, x, y, z, hp (percent), distance, hostile, exp, level}]
    bot.enemies                 hostile monsters in view, nearest first
    bot.count("health potion")  how many you carry
    bot.<tool>(args)            every world tool with the same arguments and results: await bot.walk_to({npc: "Xodet"}), await bot.attack({target: "nearest"}), bot.cast, bot.shop, bot.say, bot.use_item, bot.look_around... They throw an Error when the game refuses.
    bot.patrol_points({x,y,z,radius,monsters})  reachable spawns in walking order
    bot.patrol_to({x,y,z,monsters})             walks, stopping when prey comes close; returns {arrived, spotted}
    await bot.sleep(seconds)
    bot.on(type, async (event) => {})           react to events: heard, private_message, owner_message, npc, loot, damage_taken, attacked_by_player, player_appeared, level_up, low_health, party, trade_offer, died; "*" for all. event = {type, text, from, data}; for speech event.data.text holds the words
    await bot.waitFor(type or function, seconds)
    bot.log(...)                read later with routine_log
    bot.notify(text)            wakes you: arrives through wait_for_events

  Example, a greeter that also keeps fighting:
    bot.on("heard", async (e) => { if (/hello|oi/i.test(e.data.text)) await bot.say({text: "Hey " + e.from + "!"}); });
    while (bot.state.hp > bot.state.maxHp / 3) {
      if (bot.enemies.length) await bot.attack({target: "nearest"});
      else await bot.sleep(0.5);
    }
    bot.notify("health is low, come and see");

  Only one thing can move the character at a time: while a routine is walking, stop it before walking yourself.\
  """

  def all do
    look = [read_only: true]

    [
      Tools.tool(
        "routine_guide",
        "How to write routines: the sandbox API with an example. Read it before your first save_routine.",
        [],
        look,
        fn _, _ -> @guide end
      ),
      Tools.tool(
        "list_routines",
        "Ready-made templates, your saved routines and what is running or ended recently.",
        [],
        look,
        &offer/2
      ),
      Tools.tool(
        "read_routine",
        "Source code of a template or one of your routines.",
        [name: text()],
        look,
        &read/2
      ),
      Tools.tool(
        "save_routine",
        "Writes or replaces a routine of yours. The syntax is checked. A routine with autostart begins every time the character enters the world.",
        [
          name: about(text(pattern: "^[a-z0-9_-]{1,40}$"), "lowercase, digits, - and _"),
          description: text(maxLength: 500),
          source: text(minLength: 1, maxLength: 40_000),
          autostart: default(flag(), false)
        ],
        &save/2
      ),
      Tools.tool("delete_routine", "Deletes one of your saved routines.", [name: text()], &delete/2),
      Tools.tool(
        "start_routine",
        ~s|Starts a routine or template with parameters. Example: name "hunt", params {"at": {"x": 32440, "y": 32230, "z": 8}, "monsters": ["Troll"], "until_level": 12}. It keeps running when you disconnect.|,
        [name: text(), params: default(anything(), %{})],
        &start/2
      ),
      Tools.tool(
        "stop_routine",
        "Stops one running routine by name or id, or all of them.",
        [routine: optional(reference())],
        &stop/2
      ),
      Tools.tool(
        "routine_log",
        "Log of a running or recently ended routine.",
        [routine: reference(), lines: default(whole(minimum: 1, maximum: 200), 40)],
        look,
        &log/2
      )
    ]
  end

  # ---- what there is

  defp offer(who, _) do
    character = Being.own(who)

    [
      templates: for(one <- Sandbox.templates(), do: [name: one.name, description: one.description]),
      yours:
        for(
          one <- who.accounts.routines(character.id),
          do: [name: one.name, description: one.description, autostart: one.autostart]
        ),
      runs: Routines.runs(character.name)
    ]
  end

  defp read(who, %{name: name}) do
    (find(who, Being.own(who).id, name) || refuse(~s(no routine is called "#{name}"))).source
  end

  defp find(who, id, name) do
    Enum.find(who.accounts.routines(id), &(&1.name == name)) || Enum.find(Sandbox.templates(), &(&1.name == name))
  end

  defp save(who, routine) do
    case Sandbox.problem(routine.source) do
      nil -> :ok
      {:error, reason} -> refuse(reason)
      problem -> refuse("not saved, it does not compile: #{problem}")
    end

    who.accounts.save_routine(Being.own(who).id, routine)
    [saved: routine.name]
  end

  defp delete(who, %{name: name}), do: [deleted: who.accounts.delete_routine(Being.own(who).id, name)]

  # ---- what runs

  defp start(who, %{name: name, params: params}) do
    character = current(who)

    routine =
      find(who, Soul.find(character).id, name) ||
        refuse(~s(you have no routine called "#{name}"; list_routines shows what exists))

    id = ok!(Routines.start(character, name, routine.source, params))
    # Early mistakes show up right away.
    Process.sleep(700)
    Enum.find(Routines.runs(character), &(&1[:id] == id))
  end

  defp stop(who, arguments), do: [stopped: who |> current() |> stop_all(arguments[:routine])]

  @doc "Ends the routines of a character, or the one that is meant, and whatever they had it do."
  def stop_all(name, wanted \\ nil) do
    stopped = Routines.stop(name, wanted)
    if stopped != [] and Body.state(name), do: Acts.stop(name)
    stopped
  end

  defp log(who, %{routine: wanted, lines: lines}),
    do: Routines.log(Being.own(who).name, wanted, lines) || refuse("no such run")
end
