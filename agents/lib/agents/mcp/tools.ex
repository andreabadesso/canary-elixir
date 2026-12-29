defmodule Agents.Mcp.Tools do
  @moduledoc """
  The tools, in the order clients know them. Each is `%{name: _, description: _, takes: _,
  read_only: _, run: _}`, where `run` takes who asks and the checked arguments, and answers
  with what to tell or raises `Agents.Mcp.Refused`.

  Those with `act` are for a character in the world, and routines use them, too: it takes
  what `Agents.Mcp.Play.tool/5` says and answers without the news.
  """
  alias Agents.Mcp.Tools

  @modules [
    Tools.Being,
    Tools.Hunting,
    Tools.Senses,
    Tools.Moving,
    Tools.Talking,
    Tools.Fighting,
    Tools.Items,
    Tools.Trade,
    Tools.People,
    Tools.Knowledge,
    Tools.Attention,
    Tools.Routines,
    Tools.Notes
  ]

  @doc "Those for somebody: with the character in the address there is none to make."
  def for(%{pinned: pinned}) do
    tools = Enum.flat_map(@modules, & &1.all())
    if pinned, do: Enum.reject(tools, &(&1.name == "create_character")), else: tools
  end

  @doc "What a routine can do, by name."
  def act(name), do: Enum.find(acts(), &(&1.name == name))
  def act_names, do: Enum.map(acts(), & &1.name)
  defp acts, do: for(%{act: _} = tool <- Enum.flat_map(@modules ++ [Tools.Patrols], & &1.all()), do: tool)

  def tool(name, description, takes, options \\ [], run) do
    %{
      name: name,
      description: description,
      takes: takes,
      read_only: Keyword.get(options, :read_only, false),
      run: run
    }
  end
end
