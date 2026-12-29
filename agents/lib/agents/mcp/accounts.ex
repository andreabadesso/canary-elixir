defmodule Agents.Mcp.Accounts do
  @moduledoc "What the agents' accounts own, in the game's database: tokens, characters, notes and routines."
  alias Agents.Mcp.Refused

  @names %{
    0 => "none",
    1 => "sorcerer",
    2 => "druid",
    3 => "paladin",
    4 => "knight",
    5 => "master sorcerer",
    6 => "elder druid",
    7 => "royal paladin",
    8 => "elite knight",
    9 => "monk",
    10 => "exalted monk"
  }
  @most_characters 5
  @most_notes 100
  @most_routines 40
  @reserved ~r/\b(gm|god|admin|cm|tutor|gamemaster|staff|sample|claude|anthropic|tibia|cipsoft)\b/i
  # MariaDB's way of saying that a name is taken.
  @duplicate 1062

  @doc "The account of a token, of which only the hash is known, or nil."
  def authenticate(hash) do
    case rows("SELECT id, account_id FROM agent_tokens WHERE token_hash = ?", [hash]) do
      [[id, account]] ->
        # Nobody waits for this.
        Task.Supervisor.start_child(Agents.Tasks, fn ->
          rows("UPDATE agent_tokens SET last_used_at = ? WHERE id = ?", [now(), id])
        end)

        account

      [] ->
        nil
    end
  end

  # ---- characters, each `%{id: _, name: _, level: _, vocation: _, account: _}`

  @columns "SELECT id, name, level, vocation, account_id FROM players"

  def characters(account),
    do: for(row <- rows("#{@columns} WHERE account_id = ? AND deletion = 0 ORDER BY id", [account]), do: character(row))

  def character_named(name) do
    case rows("#{@columns} WHERE name = ? AND deletion = 0", [name]) do
      [row | _] -> character(row)
      [] -> nil
    end
  end

  defp character([id, name, level, vocation, account]),
    do: %{id: id, name: name, level: level, vocation: Map.get(@names, vocation, "unknown"), account: account}

  @doc "A character of level 8, or a refusal."
  def create_character(account, wanted, vocation, sex) do
    name =
      wanted
      |> String.split()
      |> Enum.map_join(" ", fn <<first::utf8, rest::binary>> -> String.upcase(<<first::utf8>>) <> rest end)

    cond do
      not (name =~ ~r/\A[A-Za-z][A-Za-z' ]{1,18}[A-Za-z]\z/) or length(String.split(name)) > 3 ->
        refuse("a character name has 3 to 20 letters and at most three words")

      name =~ @reserved ->
        refuse("that name is reserved")

      length(characters(account)) >= @most_characters ->
        refuse("an account holds at most #{@most_characters} characters")

      true ->
        Agents.Accounts.insert(name, account, Agents.Accounts.beginner(vocation, sex))
        character_named(name)
    end
  rescue
    error in MyXQL.Error ->
      if match?(%{mysql: %{code: @duplicate}}, error),
        do: refuse("that name is taken"),
        else: reraise(error, __STACKTRACE__)
  end

  # ---- notes

  @doc "All of them as `{topic, body}`, the latest first."
  def notes(id) do
    for [topic, body] <- rows("SELECT topic, body FROM agent_notes WHERE player_id = ? ORDER BY updated_at DESC", [id]),
        do: {topic, body}
  end

  @doc "Keeps a note in the place of the one with its topic; an empty one only takes that away."
  def save_note(id, topic, "") do
    rows("DELETE FROM agent_notes WHERE player_id = ? AND topic = ?", [id, topic])
    :ok
  end

  def save_note(id, topic, body) do
    known = notes(id)

    if length(known) >= @most_notes and not List.keymember?(known, topic, 0),
      do: refuse("you already keep #{@most_notes} notes: remove one first by saving it empty")

    rows(
      """
      INSERT INTO agent_notes (player_id, topic, body, updated_at) VALUES (?, ?, ?, ?)
      ON DUPLICATE KEY UPDATE body = VALUES(body), updated_at = VALUES(updated_at)
      """,
      [id, topic, body, now()]
    )

    :ok
  end

  # ---- routines, each `%{name: _, description: _, source: _, autostart: _}`

  def routines(id) do
    sql = "SELECT name, description, source, autostart FROM agent_routines WHERE player_id = ? ORDER BY name"

    for [name, description, source, autostart] <- rows(sql, [id]),
        do: %{name: name, description: description, source: source, autostart: autostart == 1}
  end

  @doc "Keeps a routine in the place of the one with its name."
  def save_routine(id, routine) do
    known = routines(id)

    if length(known) >= @most_routines and not Enum.any?(known, &(&1.name == routine.name)),
      do: refuse("you already keep #{@most_routines} routines: delete one first")

    rows(
      """
      INSERT INTO agent_routines (player_id, name, description, source, autostart, updated_at) VALUES (?, ?, ?, ?, ?, ?)
      ON DUPLICATE KEY UPDATE description = VALUES(description), source = VALUES(source), autostart = VALUES(autostart),
        updated_at = VALUES(updated_at)
      """,
      [id, routine.name, routine.description, routine.source, if(routine.autostart, do: 1, else: 0), now()]
    )

    :ok
  end

  @doc "Whether there was one."
  def delete_routine(id, name) do
    MyXQL.query!(Agents.Database, "DELETE FROM agent_routines WHERE player_id = ? AND name = ?", [id, name]).num_rows >
      0
  end

  defp refuse(message), do: raise(Refused, message: message)
  defp now, do: System.os_time(:millisecond)
  defp rows(sql, values), do: MyXQL.query!(Agents.Database, sql, values).rows || []
end
