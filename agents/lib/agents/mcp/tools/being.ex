defmodule Agents.Mcp.Tools.Being do
  @moduledoc "Being somebody: the characters of an account, and which of them is in the world."
  import Agents.Mcp.{Schema, Play}
  alias Agents.Body
  alias Agents.Mcp.{Diary, Routines, Sessions, Soul, Souls, Tools}
  alias Agents.Mcp.Tools.Senses

  @vocations [:sorcerer, :druid, :paladin, :knight, :monk]

  def all do
    [
      Tools.tool(
        "list_characters",
        "Your characters and whether they are in the world.",
        [],
        [read_only: true],
        &characters/2
      ),
      Tools.tool(
        "create_character",
        "Creates a level 8 character in the city of Thais with starter equipment. Knights fight up close, paladins shoot, sorcerers and druids use magic, monks punch.",
        [
          name: about(text(), "letters and spaces, a believable fantasy name"),
          vocation: one_of(Enum.map(@vocations, &to_string/1)),
          sex: one_of(["male", "female"])
        ],
        &create/2
      ),
      Tools.tool(
        "enter_world",
        "Brings a character into the world and makes it the one you play. Returns where it is, your notes and what is running.",
        [character: optional(text(), "needed only if you have several")],
        &enter/2
      ),
      Tools.tool(
        "leave_world",
        "Logs the character out safely and stops its routines. Not possible during combat.",
        [],
        &leave/2
      )
    ]
  end

  defp characters(who, _) do
    for one <- who.accounts.characters(who.account) do
      routines = one.name |> Routines.running() |> Enum.map(& &1.name)
      [name: one.name, level: one.level, vocation: one.vocation, inWorld: here?(one.name), routines: routines]
    end
  end

  defp create(who, %{name: name, vocation: vocation, sex: sex}) do
    vocation = Enum.find(@vocations, &(to_string(&1) == vocation))
    made = who.accounts.create_character(who.account, name, vocation, if(sex == "female", do: :female, else: :male))
    [created: made.name, level: made.level, vocation: made.vocation, next: "enter_world"]
  end

  defp enter(who, arguments) do
    character = own(who, arguments[:character])
    ok!(with :ok <- Souls.awake(character), do: {:ok, nil})

    unless Body.state(character.name) do
      before = Soul.want(character.name, true)

      with {:error, reason} <- Body.enter(character.name) do
        Soul.want(character.name, before)
        refuse(reason)
      end

      Body.look_in_bags(character.name)
    end

    Sessions.plays(who.token, character.name)

    Senses.look_around(%{name: character.name}, %{map: true}) ++
      [
        notes: for({topic, body} <- who.accounts.notes(character.id), do: [topic: topic, body: body]),
        routines: character.name |> Routines.running() |> Enum.map(&Routines.report/1),
        unread: character.name |> Soul.write(&Diary.unread/1) |> Enum.map(&Diary.brief/1)
      ]
  end

  defp leave(who, _) do
    name = current(who)
    Tools.Routines.stop_all(name)
    # First, or it would be brought back.
    Soul.want(name, false)

    with {:error, reason} <- Body.leave(name, false) do
      Soul.want(name, true)
      refuse(reason)
    end

    [left: name]
  end

  @doc "The character of the account that is meant, in the world or not."
  def own(who, name \\ nil) do
    wanted = who.pinned || name || Sessions.last(who.token)
    mine = who.accounts.characters(who.account)

    found =
      cond do
        wanted -> Enum.find(mine, &(String.downcase(&1.name) == String.downcase(wanted)))
        match?([_], mine) -> hd(mine)
        true -> nil
      end

    cond do
      found -> found
      mine == [] -> refuse("you have no character yet: call create_character")
      true -> refuse("choose one of your characters: #{Enum.map_join(mine, ", ", & &1.name)}")
    end
  end
end
