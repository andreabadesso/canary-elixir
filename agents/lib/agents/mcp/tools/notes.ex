defmodule Agents.Mcp.Tools.Notes do
  @moduledoc "What an agent writes down for itself: it remembers nothing else from one session to the next."
  import Agents.Mcp.Schema
  alias Agents.Mcp.Tools
  alias Agents.Mcp.Tools.Being

  def all do
    [
      Tools.tool("read_notes", "Everything you wrote down for your future self.", [], [read_only: true], &read/2),
      Tools.tool(
        "write_note",
        "Remembers something across sessions: goals, friends and enemies, good spots, prices, promises. Same topic replaces; empty body deletes.",
        [topic: text(minLength: 1, maxLength: 80), body: text(maxLength: 4000)],
        &write/2
      )
    ]
  end

  defp read(who, _) do
    for {topic, body} <- who.accounts.notes(Being.own(who).id), do: [topic: topic, body: body]
  end

  defp write(who, %{topic: topic, body: body}) do
    who.accounts.save_note(Being.own(who).id, topic, body)
    [saved: topic]
  end
end
