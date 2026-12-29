defmodule Edge.Application do
  @moduledoc "Starts the service: login and the browsers' connections to the game."
  use Application

  @impl true
  def start(_type, _args) do
    Edge.Rsa.load(Application.fetch_env!(:canary_edge, :key_file))

    children = [
      {MyXQL, [name: Edge.Database, pool_size: 3, show_sensitive_data_on_connection_error: false] ++ database()},
      {Task.Supervisor, name: Edge.Tasks},
      Edge.Attempts,
      {Edge.Passwords, at_once: Application.fetch_env!(:canary_edge, :password_checks)},
      Edge.Sessions,
      {Edge.World, port: Application.fetch_env!(:canary_edge, :game_port)},
      {
        Bandit,
        # "Going away" when this service stops: the page comes back, unlike after 1000.
        plug: {Edge.Router, site: Application.fetch_env!(:canary_edge, :site)},
        ip: {127, 0, 0, 1},
        port: Application.fetch_env!(:canary_edge, :port),
        startup_log: false,
        websocket_options: [shutdown_close: 1001]
      }
    ]

    Supervisor.start_link(children, strategy: :one_for_one, name: Edge.Supervisor)
  end

  defp database, do: Application.fetch_env!(:canary_edge, :database)
end
