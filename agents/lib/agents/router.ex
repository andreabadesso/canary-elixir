defmodule Agents.Router do
  @moduledoc """
  POST /bridge: the world tells what its characters perceived and takes the orders for them.
  And /mcp, for agents who play a character, and /api/, for the website, when `:mcp` and
  `:site` say who knows their accounts.
  """
  @behaviour Plug
  import Plug.Conn
  alias Agents.Posted

  # The world itself gives up after five seconds.
  @patience 6_000

  @impl true
  def init(options), do: options

  @impl true
  def call(%{method: "POST", path_info: ["bridge"]} = conn, options) do
    case Posted.read(conn, 16_000_000) do
      {:ok, body, conn} -> packet(conn, JSON.decode(body), options)
      {_, conn} -> json(conn, 400, %{error: "not a packet"})
    end
  end

  def call(%{path_info: ["mcp"]} = conn, options) do
    if accounts = options[:mcp], do: Agents.Mcp.Http.call(conn, accounts), else: send_resp(conn, 404, "not found")
  end

  def call(%{path_info: ["api" | _]} = conn, options) do
    if accounts = options[:site], do: Agents.Site.call(conn, accounts), else: send_resp(conn, 404, "not found")
  end

  def call(conn, _), do: send_resp(conn, 404, "not found")

  defp packet(conn, {:ok, %{} = packet}, options) do
    if Agents.Secret.known?(options[:key], packet["key"]),
      do: json(conn, 200, %{commands: Agents.Link.receive_packet(packet, @patience)}),
      else: json(conn, 403, %{error: "wrong key"})
  end

  defp packet(conn, _, _), do: json(conn, 400, %{error: "not a packet"})

  defp json(conn, status, body) do
    conn |> put_resp_content_type("application/json") |> send_resp(status, JSON.encode_to_iodata!(body))
  end
end
