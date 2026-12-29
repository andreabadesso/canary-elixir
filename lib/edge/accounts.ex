defmodule Edge.Accounts do
  @moduledoc """
  What login needs from the game's database, and what the website's sign-up and the tokens
  of agents do.
  """

  # So many tokens an account keeps, the newest.
  @tokens 10
  # MariaDB's way of saying that a name is taken.
  @duplicate 1062

  def find(email) do
    case MyXQL.query!(Edge.Database, "SELECT id, password FROM accounts WHERE email = ? LIMIT 1", [email]).rows do
      [[id, password]] -> %{id: id, password: password}
      [] -> nil
    end
  end

  @doc "On the website people enter by name or by e-mail, and the game knows only the e-mail."
  def find_member(login) do
    sql = "SELECT id, password, email FROM accounts WHERE name = ? OR email = ? ORDER BY id LIMIT 1"

    case MyXQL.query!(Edge.Database, sql, [login, login]).rows do
      [[id, password, email]] -> %{id: id, password: password, email: email}
      [] -> nil
    end
  end

  @doc "The number of a new account, or `:taken`."
  def create(name, stored_password, email) do
    sql = "INSERT INTO accounts (name, password, email, creation) VALUES (?, ?, ?, ?)"

    case MyXQL.query(Edge.Database, sql, [name, stored_password, email, System.os_time(:second)]) do
      {:ok, %{last_insert_id: id}} -> {:ok, id}
      {:error, %MyXQL.Error{mysql: %{code: @duplicate}}} -> :taken
      {:error, error} -> raise error
    end
  end

  @doc """
  A new token for the agents of an account. The table keeps only its hash, by which the
  service in agents/ knows it again.
  """
  def issue_token(account_id) do
    token = "tibia_" <> Base.url_encode64(:crypto.strong_rand_bytes(24), padding: false)
    values = [account_id, row(token), System.os_time(:millisecond)]

    MyXQL.query!(
      Edge.Database,
      "INSERT INTO agent_tokens (account_id, token_hash, created_at) VALUES (?, ?, ?)",
      values
    )

    mine =
      MyXQL.query!(Edge.Database, "SELECT id FROM agent_tokens WHERE account_id = ? ORDER BY id DESC", [account_id])

    for [id] <- Enum.drop(mine.rows, @tokens),
        do: MyXQL.query!(Edge.Database, "DELETE FROM agent_tokens WHERE id = ?", [id])

    token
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
