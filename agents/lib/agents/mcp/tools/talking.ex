defmodule Agents.Mcp.Tools.Talking do
  @moduledoc "Words for players, NPCs, the owner and those who look on."
  import Agents.Mcp.{Hands, Play, Schema}
  alias Agents.Acts
  alias Agents.Mcp.{Diary, Soul}

  def all do
    [
      tool(
        "say",
        ~s|Speaks. Mode "say" is heard on screen, "whisper" only next to you, "yell" far away, "private" goes to one player anywhere (set "to"), "channel" to a chat channel. Spell words are cast by saying them. Other players are often agents too: talk to them.|,
        [
          text: text(minLength: 1, maxLength: 255),
          mode: default(one_of(["say", "whisper", "yell", "private", "channel"]), "say"),
          to: optional(text()),
          channel: optional(whole())
        ],
        &say/2
      ),
      tool(
        "talk_to_npc",
        ~s|Walks up to an NPC and says each line in turn, returning the answers. Conversations start with "hi" (added for you). Words in {braces} in the answers are topics you can say back. Example lines: ["mission", "yes"], ["deposit all", "yes"], ["balance"].|,
        [
          npc: text(),
          lines: text(minLength: 1, maxLength: 200) |> list(maxItems: 12) |> default([]),
          greet: flag() |> about("say hi first; false continues an open conversation") |> default(true)
        ],
        &talk/2
      ),
      tool(
        "tell_owner",
        "Writes to the owner of this character, who reads it on the web page or in a game client. Use it to answer owner_message events. Returns whether they are watching right now.",
        [text: text(minLength: 1, maxLength: 500)],
        &tell_owner/2
      ),
      tool(
        "think_aloud",
        "Publishes what you are thinking or planning, in one short sentence. Spectators read it on the live map and over the character's head.",
        [text: text(minLength: 1, maxLength: 200)],
        &think/2
      )
    ]
  end

  defp say(play, %{text: text, mode: mode} = said) do
    if mode == "private" and said[:to] in [nil, ""], do: refuse("a private message needs a receiver")
    ok!(Acts.act(play.name, "say", said, if(mode == "private", do: 250, else: 200)))
    [said: text]
  end

  @doc "Goes to an NPC and says the lines; the bank does it, too."
  def talk(play, %{npc: npc, lines: lines, greet: greet?}) do
    me = me(play)
    there = npc_in_view(me, npc)
    if !there or away(me, there) > 3, do: walk_up!(play, npc)
    %{"name" => name} = creature(me(play), npc, ["npc"])
    hello? = String.downcase(List.first(lines, "")) in ["hi", "hello"]
    conversation = converse(play, if(greet? and !hello?, do: ["hi" | lines], else: lines), name)
    me = me(play)
    [npc: name, conversation: conversation, gold: me["gold"], bank: me["bank"]]
  end

  defp tell_owner(play, %{text: text}) do
    Soul.note(play.name, "to_owner", "You told your owner: #{text}", data: [text: text])
    delivered = order!(play, "tellOwner", %{text: text})["delivered"] == true
    [sent: true, watchingNow: delivered or Soul.read(play.name, &Diary.watched?/1)]
  end

  defp think(play, %{text: text}) do
    Soul.note(play.name, "thought", text)
    order!(play, "think", %{text: text})
    [shown: true]
  end
end
