defmodule Agents.Upgrade.Door do
  @moduledoc """
  Where the deploy hands over a new build, on a socket that only the service's own user can
  open: POST /check or /load with `{"package": directory, "environment": {...}}`. 200 when
  it can be loaded or was, 409 when the service has to be restarted for it, 503 when
  something was in the way for minutes, 500 when it was loaded and the service has to be
  restarted now.

  With `"otherwise": "stop"` the service ends by itself after any other answer than 200, so
  that whoever keeps it running starts the new build.
  """
  @behaviour Plug
  import Plug.Conn
  require Logger
  alias Agents.Upgrade

  @statuses %{ok: 200, restart: 409, later: 503, broken: 500}

  def child_spec(options), do: %{id: __MODULE__, start: {__MODULE__, :start_link, [options]}, type: :supervisor}

  @doc "Opens the `:socket` for builds that lie in `:builds`."
  def start_link(options) do
    {socket, options} = Keyword.pop!(options, :socket)
    # Left behind by the previous process.
    File.rm(socket)

    with {:ok, server} <-
           Bandit.start_link(plug: {__MODULE__, options}, ip: {:local, socket}, port: 0, startup_log: false) do
      File.chmod!(socket, 0o600)
      {:ok, server}
    end
  end

  @impl true
  def init(options), do: options

  @impl true
  def call(%{method: "POST", path_info: [what]} = conn, builds: builds) when what in ["check", "load"] do
    with {:ok, body, conn} <- read_body(conn),
         {:ok, %{"package" => root, "environment" => %{} = environment} = wish} <- JSON.decode(body) do
      {answer, details} =
        if in?(root, builds), do: ask(what, root, environment), else: {:restart, ["#{root} is not in #{builds}"]}

      details = if answer == :ok, do: ["#{details} modules"], else: details
      conn = send_resp(conn, @statuses[answer], Enum.map(["#{answer}" | details], &[&1, "\n"]))

      if what == "load" and answer != :ok and wish["otherwise"] == "stop" do
        Logger.warning("[upgrade] this service ends, for the new build to be started")
        System.stop()
      end

      conn
    else
      _ -> send_resp(conn, 400, "package and environment are missing\n")
    end
  end

  def call(conn, _), do: send_resp(conn, 404, "not found\n")

  defp ask("check", root, environment), do: Upgrade.check(root, environment)
  defp ask("load", root, environment), do: Upgrade.load(root, environment)

  defp in?(root, builds), do: String.starts_with?(root, builds <> "/") and Path.expand(root) == root
end
