defmodule Edge.Router do
  @moduledoc """
  The addresses that nginx sends here: those under /ws/ and, with `:site`, the two of the
  website that take a password.
  """
  @behaviour Plug
  import Plug.Conn

  # The game says something every few seconds; whoever is silent for this long is gone.
  @silence :timer.minutes(16)

  @impl true
  def init(options), do: options

  @impl true
  def call(%{method: "GET", path_info: ["ws", "7371"]} = conn, _), do: open(conn, Edge.LoginSocket, 30_000)
  def call(%{method: "GET", path_info: ["ws", "7372"]} = conn, _), do: open(conn, Edge.GameSocket, @silence)

  # ?wait=up or ?wait=away holds the answer until then, for a while.
  def call(%{method: "GET", path_info: ["ws", "world"]} = conn, _) do
    state =
      case fetch_query_params(conn).query_params do
        %{"wait" => "up"} -> Edge.World.wait(:up, 25_000)
        %{"wait" => "away"} -> Edge.World.wait(:away, 5_000)
        _ -> Edge.World.state()
      end

    conn
    |> put_resp_content_type("application/json")
    |> put_resp_header("cache-control", "no-store")
    |> put_resp_header("cross-origin-resource-policy", "same-origin")
    |> send_resp(200, JSON.encode!(%{world: state}))
  end

  def call(%{method: "POST", path_info: ["api", what]} = conn, options) when what in ["login", "register"] do
    if options[:site], do: Edge.Site.call(conn, what), else: send_resp(conn, 404, "not found")
  end

  def call(conn, _), do: send_resp(conn, 404, "not found")

  # Browsers let any site open a socket to this one: only our own page may.
  defp open(conn, socket, silence) do
    with [host] <- get_req_header(conn, "host"),
         [origin] <- get_req_header(conn, "origin"),
         true <- URI.parse(origin).authority == host do
      conn
      |> put_resp_header("sec-websocket-protocol", "binary")
      |> WebSockAdapter.upgrade(socket, address(conn),
        timeout: silence,
        max_frame_size: 65_536,
        compress: false
      )
      |> halt()
    else
      _ -> send_resp(conn, 403, "forbidden")
    end
  rescue
    WebSockAdapter.UpgradeError -> send_resp(conn, 400, "not a websocket")
  end

  @doc "Who is really there. A home or a phone gets a whole /64 of IPv6."
  def address(conn) do
    said = conn |> get_req_header("x-real-ip") |> List.first("")

    case :inet.parse_address(String.to_charlist(said)) do
      {:ok, {a, b, c, d, _, _, _, _}} when {a, b, c, d} != {0, 0, 0, 0} -> {a, b, c, d}
      {:ok, address} -> address
      _ -> conn.remote_ip
    end
  end
end
