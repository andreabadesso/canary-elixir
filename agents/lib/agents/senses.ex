defmodule Agents.Senses do
  @moduledoc """
  What an event of the world means to a character, as a list of:

    * `{:note, happening}` - something to remember, and maybe to act on
    * `{:said, text}` - its own words, which everybody around heard
    * `:hit`, `:killed`, `:died`
    * `{:shop, offers}`, `:trade`, `:trade_closed`

  What nobody here asks about, such as damage and channels, means nothing.
  """
  alias Agents.{Guide, Spot}

  # The game's numbers for ways of talking and kinds of messages.
  @loudest 3
  @failure 21
  @look 22
  @received 24
  @loot 31
  @noise [27, 28, 29, 40, 41, 43, 49]
  @numbers [23, 25, 26]
  @ailments for ailment <-
                  ~w(poisoned burning electrified drowning paralyzed drunk hexed rooted feared cursed freezing dazzled bleeding) ++
                    ["in agony"],
                do: "You are #{ailment}."

  def read(%{"kind" => "say", "text" => text} = event, me) do
    cond do
      event["authorKind"] == "monster" -> []
      # Casting and chewing are heard like speech.
      event["authorKind"] == "player" and (event["type"] > @loudest or Guide.spell?(text)) -> []
      event["authorId"] == me["id"] -> [{:said, text}]
      event["authorKind"] == "player" -> [note(:heard, text, event["author"])]
      true -> [note(:npc, text, event["author"])]
    end
  end

  def read(%{"kind" => "private", "text" => text, "author" => author}, _), do: [note(:private, text, author)]

  def read(%{"kind" => "shop"} = event, _) do
    offers =
      for {id, row} <- event["extra"] || %{} do
        [id, sub_type] = String.split(id, ":")
        [buy, sell, name] = String.split(row, "|", parts: 3)
        number = &String.to_integer/1
        %{id: number.(id), sub_type: number.(sub_type), buy: number.(buy), sell: number.(sell), name: name}
      end

    [{:shop, offers}]
  end

  def read(%{"kind" => "trade"}, _), do: [:trade]
  def read(%{"kind" => "trade_close"}, _), do: [:trade_closed]
  def read(%{"kind" => "death"}, _), do: [:died]
  def read(%{"kind" => "text", "type" => type, "text" => text}, _), do: message(type, text)
  def read(_, _), do: []

  defp message(_, ""), do: []
  defp message(type, _) when type in @noise or type in @numbers, do: []
  # Sent like a refusal, but it is about the message or the body, not about the last order.
  defp message(@failure, "Message sent to " <> _), do: []
  defp message(@failure, text), do: if(text in @ailments, do: [], else: [note(:refused, text)])
  defp message(@received, _), do: [:hit]
  defp message(@look, text), do: [note(:message, text)]

  defp message(@loot, "Loot of " <> _), do: [:killed]
  defp message(_, text), do: [note(:message, text)]

  defp note(type, text, from \\ nil), do: {:note, %{type: type, text: text, from: from}}

  @doc "Monsters that would fight back, nearest first, each with its distance."
  def enemies(me) do
    here = Spot.at(me["pos"])

    for(
      %{"kind" => "monster"} = creature <- me["creatures"],
      !creature["master"] and Guide.hostile?(creature["name"]),
      do: Map.put(creature, "distance", Spot.distance(Spot.at(creature), here))
    )
    |> Enum.sort_by(& &1["distance"])
  end

  def creature(me, id), do: Enum.find(me["creatures"], &(&1["id"] == id))
end
