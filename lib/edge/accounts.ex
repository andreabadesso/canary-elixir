defmodule Edge.Accounts do
  @moduledoc "What login needs from the game's database."

  def find(email) do
    case MyXQL.query!(Edge.Database, "SELECT id, password FROM accounts WHERE email = ? LIMIT 1", [email]).rows do
      [[id, password]] -> %{id: id, password: password}
      [] -> nil
    end
  end

  def password(id) do
    case MyXQL.query!(Edge.Database, "SELECT password FROM accounts WHERE id = ?", [id]).rows do
      [[password]] -> password
      [] -> nil
    end
  end

  def characters(id) do
    MyXQL.query!(Edge.Database, "SELECT name FROM players WHERE account_id = ? AND deletion = 0 ORDER BY name", [id]).rows
    |> List.flatten()
  end

  @doc "The client shows the message of the day again when its number changes; the world counts."
  def motd_number do
    case MyXQL.query!(Edge.Database, "SELECT value FROM server_config WHERE config = 'motd_num'").rows do
      [[number]] -> number
      [] -> "0"
    end
  end

  @doc "Lets the world accept a ticket once, in the table where it looks for sessions."
  def admit(ticket, account_id, seconds) do
    MyXQL.query!(Edge.Database, "INSERT INTO account_sessions (id, account_id, expires) VALUES (?, ?, ?)", [
      row(ticket),
      account_id,
      System.os_time(:second) + seconds
    ])

    :ok
  end

  def forget(ticket) do
    MyXQL.query!(Edge.Database, "DELETE FROM account_sessions WHERE id = ?", [row(ticket)])
    :ok
  end

  def forget_old do
    MyXQL.query!(Edge.Database, "DELETE FROM account_sessions WHERE expires < ?", [System.os_time(:second)])
    :ok
  end

  defp row(ticket), do: Base.encode16(:crypto.hash(:sha256, ticket), case: :lower)
end
