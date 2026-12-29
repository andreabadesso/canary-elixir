defmodule Agents.Mcp.Diary do
  @moduledoc """
  What a character went through, for the agent who plays it: every event it can ask about,
  numbered, and the sums of the session. Each is `%{seq: _, at: _, type: _, text: _,
  from: _, from_kind: _, data: _, notable: _}`; a notable one is worth waking somebody up for.

  `Agents.Senses` keeps only what the service itself acts on, so this reads the events of
  the world a second time.
  """
  alias Agents.{Guide, Spot}

  @types ~w(heard private_message owner_message npc channel party trade_offer trade_closed player_appeared
            attacked_by_player low_health level_up level_down died respawned routine_says routine_ended loot experience
            damage_taken damage_dealt healed condition refused message window owner_watching left_world)
  @kept 600

  # The game's numbers for ways of talking and kinds of messages.
  @whisper 2
  @yell 3
  @failure 21
  @look 22
  @dealt 23
  @received 24
  @healed 25
  @experience 26
  @loot 31
  @trade 32
  @party [34, 35]
  @noise [27, 28, 29, 40, 41, 43, 49]
  @ailment ~r/\AYou are (poisoned|burning|electrified|drowning|paralyzed|drunk|hexed|rooted|feared|cursed|freezing|dazzled|bleeding|in agony)\.\z/
  @attacker ~r/due to (?:an )?(?:attack|critical attack) by (.+?)\.?\z/
  @prey ~r/\ALoot of (?:an? |the )?([^:]+?)(?: \([^)]*\))?: (.*?)\.?\z/i
  @named ~r/\{\d+\|([^}]*)\}/

  @enforce_keys [:since]
  defstruct [
    :since,
    :body,
    :modal,
    :trade,
    :start_exp,
    :start_level,
    # The last thing it thought aloud.
    :thought,
    seq: 0,
    # How far the agent was told.
    told: 0,
    # Newest first.
    events: [],
    # When, the latest first.
    deaths: [],
    kills: %{},
    loot: %{},
    low_at: 0,
    bullied_at: 0,
    died_at: 0,
    # When its owner last had the page open.
    visited_at: 0
  ]

  @doc "The kinds of events an agent can wait for."
  def types, do: @types

  def new, do: %__MODULE__{since: now()}

  def note(diary, type, text, more \\ []) do
    event =
      Map.merge(
        %{seq: diary.seq + 1, at: now(), type: type, text: text, from: nil, from_kind: nil, data: nil, notable: false},
        Map.new(more)
      )

    thought = if type == "thought", do: event, else: diary.thought
    %{diary | seq: event.seq, events: Enum.take([event | diary.events], @kept), thought: thought}
  end

  @doc "Its owner looks at the website."
  def visited(diary), do: %{diary | visited_at: now()}
  def watched?(diary), do: now() - diary.visited_at < 10_000

  @doc "What happened after that, oldest first."
  def since(diary, seq), do: diary.events |> Enum.take_while(&(&1.seq > seq)) |> Enum.reverse()

  @doc "The notable things the agent was not told yet; from now on it was."
  def unread(diary), do: {for(event <- since(diary, diary.told), event.notable, do: event), %{diary | told: diary.seq}}

  # ---- what the world says of the body

  def see(%{body: nil} = diary, body),
    do: %{
      diary
      | body: body,
        start_exp: diary.start_exp || body["exp"],
        start_level: diary.start_level || body["level"]
    }

  def see(%{body: before} = diary, body) do
    %{diary | body: body}
    |> level(before["level"], body["level"])
    |> health(body)
    |> owner(before, body)
    |> company(before, body)
  end

  defp level(diary, before, now) when now > before,
    do: note(diary, "level_up", "You advanced from level #{before} to #{now}.", notable: true)

  defp level(diary, before, now) when now < before,
    do: note(diary, "level_down", "You fell from level #{before} to #{now}.", notable: true)

  defp level(diary, _, _), do: diary

  defp health(diary, body) do
    if body["hp"] < body["maxHp"] * 0.3 and now() - diary.low_at > 15_000 do
      note(%{diary | low_at: now()}, "low_health", "Your health is down to #{body["hp"]}/#{body["maxHp"]}.",
        notable: true
      )
    else
      diary
    end
  end

  defp owner(diary, %{"client" => false}, %{"client" => true}),
    do: note(diary, "owner_watching", "Your owner is now watching through a game client.", notable: true)

  defp owner(diary, %{"client" => true}, %{"client" => false}),
    do: note(diary, "owner_left", "Your owner closed the game client.")

  defp owner(diary, _, _), do: diary

  # After a jump everybody around is new, and nobody appeared.
  defp company(diary, before, body) do
    seen = MapSet.new(before["creatures"], & &1["id"])

    if Spot.distance(Spot.at(before["pos"]), Spot.at(body["pos"])) < 3 do
      for %{"kind" => "player"} = one <- body["creatures"], one["id"] not in seen, reduce: diary do
        diary ->
          text = "#{one["name"]} (level #{one["level"]} #{one["vocation"]}) came into view."
          note(diary, "player_appeared", text, from: one["name"], from_kind: "player", data: [id: one["id"]])
      end
    else
      diary
    end
  end

  @doc "It is not in the world any more; whoever just died hears nothing new."
  def lost(diary) do
    if now() - diary.died_at < 10_000,
      do: diary,
      else: note(diary, "left_world", "You are no longer in the world.", notable: true)
  end

  def back(diary, body) do
    where = Guide.describe(Spot.at(body["pos"]))
    note(diary, "respawned", "You are back in the world at #{where}.", notable: true)
  end

  # ---- what it hears

  # From those who hunt along with it.
  def hear(diary, {:note, %{type: type, text: text}}), do: note(diary, to_string(type), text, notable: true)

  def hear(diary, %{"kind" => "say", "text" => text, "author" => author, "authorKind" => kind} = event) do
    cond do
      event["authorId"] == diary.body["id"] or kind == "monster" -> diary
      # Casting and chewing are heard like speech.
      kind == "player" and (event["type"] > @yell or Guide.spell?(text)) -> diary
      true -> speech(diary, kind, author, voice(event["type"]), text)
    end
  end

  def hear(diary, %{"kind" => "private", "text" => text, "author" => author}),
    do:
      note(diary, "private_message", "#{author} to you: #{text}",
        from: author,
        from_kind: "player",
        data: [text: text],
        notable: true
      )

  def hear(diary, %{"kind" => "channel", "text" => text, "author" => author, "channel" => channel}) do
    if author == diary.body["name"],
      do: diary,
      else:
        note(diary, "channel", "[channel #{channel}] #{author}: #{text}",
          from: author,
          data: [text: text, channel: channel]
        )
  end

  def hear(diary, %{"kind" => "owner", "text" => text}),
    do: note(diary, "owner_message", "Your owner says: #{text}", from: "owner", data: [text: text], notable: true)

  def hear(diary, %{"kind" => "shop", "author" => author} = event),
    do: note(diary, "shop_opened", "#{author} shows you #{map_size(extra(event))} offers.", from: author)

  def hear(diary, %{"kind" => "modal", "text" => text, "author" => title} = event) do
    pick = fn prefix ->
      for {key, value} <- extra(event),
          String.starts_with?(key, prefix),
          into: %{},
          do: {String.replace_prefix(key, prefix, ""), value}
    end

    modal = [id: event["type"], title: title, text: text, buttons: pick.("button:"), choices: pick.("choice:")]
    note(%{diary | modal: modal}, "window", "#{title}: #{text}", data: modal, notable: true)
  end

  # Mine, and then theirs.
  def hear(diary, %{"kind" => "trade", "type" => 1, "text" => text, "author" => author}) do
    trade = diary.trade || [partner: "", offers: [], receives: []]
    trade = Keyword.update!(trade, :offers, &(&1 ++ [text]))
    note(%{diary | trade: trade}, "trade_offer", "You offered #{text}.", from: author)
  end

  def hear(diary, %{"kind" => "trade", "text" => text, "author" => author} = event) do
    trade = diary.trade || [partner: "", offers: [], receives: []]
    trade = trade |> Keyword.update!(:receives, &(&1 ++ [text])) |> Keyword.replace!(:partner, author)
    inside = with contents when contents not in [nil, ""] <- extra(event)["contents"], do: " containing #{contents}"
    note(%{diary | trade: trade}, "trade_offer", "#{author} offers you #{text}#{inside}.", from: author, notable: true)
  end

  def hear(%{trade: nil} = diary, %{"kind" => "trade_close"}), do: diary

  def hear(diary, %{"kind" => "trade_close"}),
    do: note(%{diary | trade: nil}, "trade_closed", "The trade window closed.")

  def hear(diary, %{"kind" => "death"}) do
    note(%{diary | deaths: [now() | diary.deaths], died_at: now()}, "died", "You died and will wake up at your temple.",
      notable: true
    )
  end

  def hear(diary, %{"kind" => "text", "type" => type, "text" => text}) when text != "" and type not in @noise,
    do: read(diary, type, text)

  def hear(diary, _), do: diary

  defp speech(diary, "player", author, voice, text),
    do:
      note(diary, "heard", "#{author} #{voice}: #{text}",
        from: author,
        from_kind: "player",
        data: [text: text],
        notable: true
      )

  defp speech(diary, kind, author, voice, text),
    do: note(diary, "npc", "#{author} #{voice}: #{text}", from: author, from_kind: kind, data: [text: text])

  defp voice(@whisper), do: "whispers"
  defp voice(@yell), do: "yells"
  defp voice(_), do: "says"

  # The world writes an empty table as a list.
  defp extra(%{"extra" => %{} = extra}), do: extra
  defp extra(_), do: %{}

  # Sent like a refusal, but it is about the message or the body, not about the last order.
  defp read(diary, @failure, "Message sent to " <> _), do: diary
  defp read(diary, @failure, text), do: note(diary, if(text =~ @ailment, do: "condition", else: "refused"), text)
  defp read(diary, @received, text), do: diary |> bullied(text) |> note("damage_taken", text)
  defp read(diary, @dealt, text), do: note(diary, "damage_dealt", text)
  defp read(diary, @healed, text), do: note(diary, "healed", text)
  defp read(diary, @experience, text), do: note(diary, "experience", text)

  defp read(diary, @loot, text),
    do: diary |> count(Regex.run(@prey, text)) |> note("loot", String.replace(text, @named, "\\1"))

  defp read(diary, type, text) do
    case Regex.run(~r/\A(.+) wants to trade with you\.?\z/, text) do
      [_, suitor] ->
        text = "#{text} Look with trade_with_player, giving something in return."
        note(diary, "trade_offer", text, from: suitor, from_kind: "player", notable: true)

      nil when type == @look ->
        note(diary, "look", text)

      nil when type == @trade ->
        note(diary, "trade_info", text)

      nil when type in @party ->
        note(diary, "party", text, notable: true)

      nil ->
        note(diary, "message", text)
    end
  end

  defp bullied(diary, text) do
    with [_, attacker] <- Regex.run(@attacker, text),
         name = attacker |> String.replace(~r/\A(an?|the) /, "") |> String.downcase(),
         %{} = bully <-
           Enum.find(diary.body["creatures"], &(&1["kind"] == "player" and String.downcase(&1["name"]) == name)),
         true <- !bully["party"] and now() - diary.bullied_at > 10_000 do
      text = "#{bully["name"]} (level #{bully["level"]}) is attacking you!"

      note(%{diary | bullied_at: now()}, "attacked_by_player", text,
        from: bully["name"],
        from_kind: "player",
        data: [id: bully["id"]],
        notable: true
      )
    else
      _ -> diary
    end
  end

  defp count(diary, nil), do: diary

  defp count(diary, [_, prey, things]) do
    loot =
      for thing <- String.split(things, ", "), reduce: diary.loot do
        loot ->
          [_, count, name] = Regex.run(~r/\A(?:(\d+) |an? )?(.*)\z/s, String.replace(thing, @named, "\\1"))
          count = if count == "", do: 1, else: String.to_integer(count)
          if name in ["", "nothing"], do: loot, else: Map.update(loot, name, count, &(&1 + count))
      end

    %{diary | loot: loot, kills: Map.update(diary.kills, prey, 1, &(&1 + 1))}
  end

  # ---- for the agent

  @doc "An event as the tools tell it."
  def brief(event) do
    [
      seq: event.seq,
      secondsAgo: round((now() - event.at) / 1000),
      type: event.type,
      text: event.text,
      data: if(event.type not in ["heard", "npc"], do: event.data)
    ]
  end

  @doc "What this session brought."
  def session(diary) do
    hours = max((now() - diary.since) / 3_600_000, 1 / 120)
    gained = if diary.body, do: diary.body["exp"] - diary.start_exp, else: 0

    [
      minutes: round(hours * 60),
      experienceGained: gained,
      experiencePerHour: round(gained / hours),
      levelsGained: if(diary.body, do: diary.body["level"] - diary.start_level, else: 0),
      deaths: length(diary.deaths),
      kills: diary.kills,
      loot: diary.loot
    ]
  end

  defp now, do: System.os_time(:millisecond)
end
