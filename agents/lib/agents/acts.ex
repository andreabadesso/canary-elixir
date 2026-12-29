defmodule Agents.Acts do
  @moduledoc "What a character can do, one act at a time: `{:ok, _}`, or `{:error, reason}` when the game refuses."
  alias Agents.{Body, Senses}

  @doc "Gives an order and waits long enough to hear whether the game refused it. Answers with what it said."
  def act(name, op, args \\ %{}, settle \\ 350) do
    seq = Body.last(name)

    with {:ok, _} <- Body.order(name, op, args) do
      Process.sleep(settle)
      heard = Body.since(name, seq)

      case Enum.find(heard, &(&1.type == :refused)) do
        nil -> {:ok, for(%{type: :message, text: text} <- heard, do: text)}
        refusal -> {:error, refusal.text}
      end
    end
  end

  def attack(name, creature), do: act(name, "attack", %{creature: creature}, 150)
  def stop(name), do: Body.order(name, "stop")

  @doc "Casts the first of these spells that the game accepts."
  def cast(name, spells), do: Enum.any?(spells, &match?({:ok, _}, act(name, "say", %{text: &1}, 250)))

  @doc "Says something aloud, or in private to somebody."
  def say(name, text, to \\ nil)
  def say(name, text, nil), do: act(name, "say", %{text: text}, 200)
  def say(name, text, to), do: act(name, "say", %{text: text, mode: "private", to: to}, 250)

  @doc "Drinks a carried potion."
  def drink(name, potion) do
    case Enum.find(Body.look_in_bags(name)["carried"], &(&1.name == potion)) do
      nil -> {:error, "no #{potion} left"}
      %{id: id} -> act(name, "useOn", %{item: %{id: id}, target: %{self: true}}, 500)
    end
  end

  @doc "`join` the party of a player in view, or `invite` one."
  def party(name, action, player) do
    with %{"creatures" => creatures} <- Body.state(name),
         %{"id" => id} <- Enum.find(creatures, &(&1["kind"] == "player" and &1["name"] == player)) do
      act(name, "party", %{action: action, target: id, active: true}, 400)
    else
      nil -> {:error, "#{player} is not in view"}
    end
  end

  @doc "Says each line to the people around, and answers with what `npc` said to each."
  def converse(name, lines, npc) do
    for line <- lines do
      seq = Body.last(name)
      hears? = &(&1.type == :npc and &1.from == npc)

      with {:ok, _} <- Body.order(name, "say", %{mode: "npc", text: line}) do
        first = Body.wait(name, seq, 2_200, hears?)
        # Longer answers come in several messages; the game also ignores faster talk.
        Process.sleep(if first, do: 700, else: 100)
      end

      for event <- Body.since(name, seq), hears?.(event), do: event.text
    end
  end

  @doc "How many of an item it carries."
  def count(me, item) when is_binary(item), do: Enum.sum(for one <- me["carried"], one.name == item, do: one.count)
  def count(me, id), do: Enum.sum(for one <- me["carried"], one.id == id, do: one.count)

  @doc "Turns on a monster unless it already fights it."
  def turn_on(name, me, monster) do
    if me["target"] != monster["id"], do: attack(name, monster["id"]), else: {:ok, []}
  end

  @doc "A monster within so many tiles, the nearest."
  def foe(me, within), do: me |> Senses.enemies() |> Enum.find(&(&1["distance"] <= within))
end
