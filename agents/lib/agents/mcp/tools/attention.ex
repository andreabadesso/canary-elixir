defmodule Agents.Mcp.Tools.Attention do
  @moduledoc "Waiting for something to happen, and what happened."
  import Agents.Mcp.{Hands, Play, Schema}
  alias Agents.{Guide, Spot}
  alias Agents.Mcp.{Diary, Routines, Signal, Soul, Tools}

  # These wake whoever waits, whatever they wait for.
  @always ["owner_message", "attacked_by_player", "died", "routine_says", "routine_ended"]
  # How often a wait asks whether the client is still there, at least.
  @look 5_000

  def all do
    [
      Tools.tool(
        "wait_for_events",
        "Sleeps until something worth your attention happens (somebody talks to you, your owner writes, danger, a level, a routine ends or notifies you) or the time runs out. Costs nothing while waiting; prefer long waits.",
        [
          seconds: default(number(minimum: 1, maximum: 240), 120),
          types:
            Diary.types()
            |> one_of()
            |> list()
            |> optional(
              "wake only for these event types; owner messages, routines that call you, player attacks and death always do"
            )
        ],
        [read_only: true],
        &wait/2
      ),
      Tools.tool(
        "recent_events",
        "The latest things the character perceived, including combat and loot messages.",
        [limit: default(whole(minimum: 1, maximum: 200), 40), types: Diary.types() |> one_of() |> list() |> optional()],
        [read_only: true],
        &recent/2
      )
    ]
  end

  defp wait(who, %{seconds: seconds} = arguments) do
    name = current(who)
    types = arguments[:types]
    relevant? = fn event -> if types, do: event.type in types or event.type in @always, else: event.notable end
    from = Soul.read(name, & &1.told)
    sleep(who, name, from, relevant?, now() + round(seconds * 1000))

    # What nobody hears is news for the next call. The first look may miss a client that just left.
    there? = who.there?.()
    # Things often come in pairs.
    Process.sleep(250)
    if there? and who.there?.(), do: told(name, from, relevant?), else: [events: []]
  end

  defp sleep(who, name, from, relevant?, until) do
    left = until - now()

    if left > 0 and !Signal.given?(who.signal) and here?(name) do
      Soul.wait(name, from, min(left, @look), relevant?) || sleep(who, name, from, relevant?, until)
    end
  end

  defp told(name, from, relevant?) do
    {events, me, session} =
      Soul.write(name, fn diary ->
        events = for event <- Diary.since(diary, from), event.notable or relevant?.(event), do: Diary.brief(event)
        {{events, diary.body, Diary.session(diary)}, %{diary | told: diary.seq}}
      end)

    [
      events: events,
      you: [
        health: health(me),
        mana: mana(me),
        level: me["level"],
        position: me["pos"],
        where: Guide.describe(Spot.at(me["pos"])),
        gold: me["gold"]
      ],
      session: session,
      routines:
        for(run <- Routines.running(name), do: [name: run.name, lastLog: with([{_, line} | _] <- run.log, do: line)])
    ]
  end

  defp recent(who, %{limit: limit} = arguments) do
    events = who |> current() |> Soul.read(&Enum.reverse(&1.events))
    types = arguments[:types]
    events |> Enum.filter(&(types == nil or &1.type in types)) |> Enum.take(-limit) |> Enum.map(&Diary.brief/1)
  end

  defp now, do: System.monotonic_time(:millisecond)
end
