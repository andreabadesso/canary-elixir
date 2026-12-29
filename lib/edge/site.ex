defmodule Edge.Site do
  @moduledoc """
  POST /api/login and /api/register: a name and a password for a token. With the token the
  page and the agents of its owner go to the service in agents/, which never sees a
  password. Same words and same limits as the gateway in TypeScript, which nginx asked before.
  """
  import Plug.Conn
  require Logger
  alias Edge.{Accounts, Attempts, Passwords, Words}

  @largest 64 * 1024

  def call(conn, what) do
    if json?(conn) do
      # From here on with the connection as it is after the reading.
      case read_body(conn, length: @largest) do
        {:ok, body, conn} -> answer(conn, what, JSON.decode(body))
        {:more, _, conn} -> conn |> put_resp_header("connection", "close") |> say(413, %{error: "too large"})
        {:error, _} -> conn |> put_resp_header("connection", "close") |> say(400, %{error: "invalid JSON"})
      end
    else
      send_resp(conn, 404, "not found")
    end
  end

  # What an unasked page cannot send from another site.
  defp json?(conn),
    do: conn |> get_req_header("content-type") |> List.first("") |> String.starts_with?("application/json")

  defp answer(conn, _, {:error, _}), do: say(conn, 400, %{error: "invalid JSON"})

  defp answer(conn, what, {:ok, input}) do
    [login, password] = for key <- ["login", "password"], do: text(input, key)

    if Attempts.turn?({what, String.downcase(login)}) do
      case enter(what, login, password) do
        {:ok, account, email} -> say(conn, 200, %{token: Accounts.issue_token(account), email: email})
        {:refused, why} -> say(conn, 400, %{error: why})
        :busy -> say(conn, 503, %{error: Words.say(:busy)})
      end
    else
      say(conn, 400, %{error: "muitas tentativas: espere alguns minutos"})
    end
  rescue
    error in [DBConnection.ConnectionError, MyXQL.Error] ->
      Logger.error("#{what} without the database: #{error |> Exception.message() |> String.split("\n") |> hd()}")
      say(conn, 503, %{error: Words.say(:database)})
  end

  defp enter("login", login, password) do
    account = Accounts.find_member(String.downcase(login))

    # A name nobody has takes as long as a wrong password.
    case if(account, do: Passwords.check(password, account.password), else: Passwords.pretend(password)) do
      {:ok, true} when account != nil -> {:ok, account.id, account.email}
      {:ok, _} -> {:refused, "login ou senha incorretos"}
      :busy -> :busy
    end
  end

  # The game client logs in with `login@agents` and the same password.
  defp enter("register", login, password) do
    name = String.downcase(login)

    cond do
      not (login =~ ~r/\A[a-z0-9_.-]{3,24}\z/i) ->
        {:refused, "o login precisa ter de 3 a 24 letras ou números"}

      length_in_browser(password) not in 8..64 ->
        {:refused, "a senha precisa ter de 8 a 64 caracteres"}

      true ->
        with {:ok, stored} <- Passwords.store(password),
             {:ok, id} <- Accounts.create(name, stored, "#{name}@agents") do
          {:ok, id, "#{name}@agents"}
        else
          :taken -> {:refused, "esse login já existe"}
          :busy -> :busy
        end
    end
  end

  # As the page counts when it checks the same: in pieces of UTF-16.
  defp length_in_browser(text), do: text |> :unicode.characters_to_binary(:utf8, :utf16) |> byte_size() |> div(2)

  defp text(%{} = input, key), do: with(value when not is_binary(value) <- input[key], do: "")
  defp text(_, _), do: ""

  defp say(conn, status, answer) do
    conn |> put_resp_content_type("application/json") |> send_resp(status, JSON.encode!(answer))
  end
end
