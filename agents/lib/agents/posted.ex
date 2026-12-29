defmodule Agents.Posted do
  @moduledoc """
  Reads what somebody posted. The answer, a refusal too, has to go out on the connection as
  it is afterwards: with the one from before the server would look for the body again, and
  take the next request for it.
  """
  import Plug.Conn

  # What is read of a larger one before it is refused.
  @poured 32 * 1024 * 1024
  @piece 1024 * 1024

  @doc "`{:ok, body, conn}`, `{:too_large, conn}` or `{:broken, conn}` when it never came whole."
  def read(conn, largest) do
    case read_body(conn, length: largest) do
      {:ok, body, conn} -> {:ok, body, conn}
      {:more, _, conn} -> {:too_large, pour_away(conn, @poured)}
      {:error, _} -> {:broken, last(conn)}
    end
  end

  # Closing on a client that still sends can cost it the answer, so it may finish, within limits.
  defp pour_away(conn, left) when left <= 0, do: last(conn)

  defp pour_away(conn, left) do
    case read_body(conn, length: @piece) do
      {:more, _, conn} -> pour_away(conn, left - @piece)
      {:ok, _, conn} -> conn
      {:error, _} -> last(conn)
    end
  end

  defp last(conn), do: put_resp_header(conn, "connection", "close")
end
