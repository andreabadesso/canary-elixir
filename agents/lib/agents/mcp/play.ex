defmodule Agents.Mcp.Play do
  @moduledoc """
  What the tools for a character in the world have in common: which character is meant,
  when to come back early, and the news that go with every result.
  """
  alias Agents.{Body, Guide, Spot}
  alias Agents.Mcp.{Diary, Refused, Sessions, Signal, Soul, Tools}

  # Long tools come back this soon, so that the agent can react to the world.
  @longest 240_000
  # Tools during which something urgent is worth coming back early.
  @interruptible ["walk_to", "attack", "shop", "talk_to_npc"]

  @doc """
  A tool for a character that is in the world. Its function gets `%{name: _, signal: _,
  until: _, owner: _}`, to ask `over?/1` about, and the arguments; `owner` is `"agent"` or
  the routine that uses it; it answers with pairs or a list.
  """
  def tool(name, description, takes, options \\ [], run) do
    name
    |> Tools.tool(description, takes, options, fn who, arguments -> play(name, run, who, arguments) end)
    # For the routines, which do the same without anybody to tell the news.
    |> Map.put(:act, run)
  end

  defp play(tool, run, who, arguments) do
    name = current(who)
    play = %{name: name, signal: who.signal, until: now() + @longest, owner: "agent"}
    if tool in @interruptible, do: Soul.watch(name, who.signal)
    result = tried(run, play, arguments)
    urgent = if tool in @interruptible, do: Soul.unwatch(name, who.signal)
    with {:broken, kind, reason, stack} <- result, do: :erlang.raise(kind, reason, stack)
    news = if tool == "examine", do: [], else: news(name)

    case result do
      {:ok, list} when is_list(list) -> if(pairs?(list), do: list ++ news, else: [{:result, list} | news])
      {:ok, map} -> Map.to_list(map) ++ news
      {:refused, _} when urgent != nil -> [interrupted: "#{urgent.type}: #{urgent.text}"] ++ whereabouts(name) ++ news
      {:refused, message} -> refused(message, play, news)
    end
  end

  defp tried(run, play, arguments) do
    {:ok, run.(play, arguments)}
  rescue
    refused in Refused -> {:refused, refused.message}
  catch
    :exit, {:shutdown, :gone} -> {:refused, "the character left the world"}
    kind, reason -> {:broken, kind, reason, __STACKTRACE__}
  end

  defp refused(message, play, news) do
    cond do
      now() > play.until ->
        text = "this is taking long, so you get a moment to look around. Call it again to continue"
        [unfinished: text] ++ whereabouts(play.name) ++ news

      news != [] ->
        refuse(Agents.Mcp.Text.encode([error: message] ++ news))

      true ->
        refuse(message)
    end
  end

  defp pairs?([{_, _} | _]), do: true
  defp pairs?(_), do: false

  defp whereabouts(name) do
    at = Soul.read(name, & &1.body["pos"])
    [position: at, where: Guide.describe(Spot.at(at))]
  end

  defp news(name) do
    case Soul.write(name, &Diary.unread/1) do
      [] -> []
      events -> [meanwhile: Enum.map(events, &Diary.brief/1)]
    end
  end

  @doc "Whether to come to an end: something urgent, nobody listening, or simply long enough."
  def over?(play), do: Signal.given?(play.signal) or now() > play.until

  def refuse(message), do: raise(Refused, message: message)

  @doc "What an act answered, or its refusal as one of the tool."
  def ok!({:ok, answer}), do: answer
  def ok!({:error, reason}), do: refuse(reason)

  @doc "An order to the character's body in the world."
  def order!(play, op, arguments \\ %{}), do: play.name |> Body.order(op, arguments) |> ok!()

  @doc "The character as the world last said, or a refusal when it is not there."
  def me(play), do: Body.state(play.name) || refuse("#{play.name} is not in the world")

  defp now, do: System.monotonic_time(:millisecond)

  # ---- who is meant

  @doc "The name of the character somebody plays at the moment, which is in the world."
  def current(who) do
    name =
      who.pinned || Sessions.last(who.token) || only(who) || refuse("no character selected: call enter_world first")

    character =
      Soul.find(name) || who.accounts.character_named(name) || refuse("no character is called #{name}")

    if character.account != who.account, do: refuse("that character belongs to somebody else")

    if !Soul.find(character.name) or !returning?(character.name, 60),
      do: refuse("#{name} is not in the world: call enter_world")

    character.name
  end

  # After a restart: the only character in the world is the one meant.
  defp only(who) do
    case for(%{name: name} <- who.accounts.characters(who.account), here?(name), do: name) do
      [name] -> name
      _ -> nil
    end
  end

  def here?(name), do: Soul.find(name) != nil and Body.state(name) != nil

  # Somebody who died is back in a moment.
  defp returning?(name, patience) do
    cond do
      Body.state(name) -> true
      patience == 0 or !Soul.wanted?(name) -> false
      true -> Process.sleep(200) && returning?(name, patience - 1)
    end
  end
end
