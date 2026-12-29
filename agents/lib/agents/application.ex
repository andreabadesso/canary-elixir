defmodule Agents.Application do
  @moduledoc "Starts the bridge between the world and whoever plays its characters."
  use Application

  @impl true
  def start(_type, _args) do
    key = Application.fetch_env!(:canary_agents, :key_file) |> File.read!() |> String.trim() |> Agents.Secret.new()
    # Nil when this service does everything the gateway did.
    gateway = Application.fetch_env!(:canary_agents, :gateway)
    database = Application.fetch_env!(:canary_agents, :database)

    mcp? = Application.fetch_env!(:canary_agents, :mcp)
    site? = gateway == nil or Application.get_env(:canary_agents, :site, false)

    options = [
      atlas: Application.fetch_env!(:canary_agents, :atlas),
      players: Application.fetch_env!(:canary_agents, :players),
      parties: Application.get_env(:canary_agents, :parties),
      site: site?,
      model: Application.get_env(:canary_agents, :model),
      god: Application.get_env(:canary_agents, :god),
      mcp:
        mcp? &&
          [
            accounts: Agents.Mcp.Accounts,
            file: Application.get_env(:canary_agents, :mcp_file),
            routines: Application.get_env(:canary_agents, :routines)
          ]
    ]

    children =
      [{MyXQL, [name: Agents.Database, pool_size: 1, show_sensitive_data_on_connection_error: false] ++ database}] ++
        children(key, gateway, Agents.Accounts, options) ++
        [
          {Bandit,
           plug: {Agents.Router, key: key, mcp: mcp? && Agents.Mcp.Accounts, site: site? && Agents.Mcp.Accounts},
           ip: {127, 0, 0, 1},
           port: Application.fetch_env!(:canary_agents, :port),
           startup_log: false}
        ]

    service = %{
      id: :service,
      type: :supervisor,
      start: {Supervisor, :start_link, [children, [strategy: :rest_for_one, name: Agents.Supervisor]]}
    }

    # When the service gives up, all of it ends.
    Supervisor.start_link([service | upgrades(Application.get_env(:canary_agents, :upgrades))],
      strategy: :one_for_one,
      max_restarts: 0
    )
  end

  defp upgrades(nil), do: []

  # Beside the service: whatever happens to these two, it goes on without them, and they
  # are still there when much of it falls with the new code.
  defp upgrades(socket) do
    door = {Agents.Upgrade.Door, socket: socket, builds: Application.fetch_env!(:canary_agents, :builds)}

    for {module, _} = child <- [{Agents.Upgrade, root: :code.root_dir()}, door],
        do: Supervisor.child_spec(child, id: module, restart: :temporary)
  end

  @doc """
  Everything that does not touch the database or a port. `atlas` is where the map is,
  unless it is loaded already, and `players` how many of the synthetic players play.
  With `parties`, options of `Agents.Hunting.Parties`, companions are hired here and not
  by the gateway, and with `mcp`, those of `Agents.Mcp.Supervisor`, agents play here.
  With `site` the website asks here and not at the gateway what happens in the world.
  Without a gateway (nil) `model` says what the language model may cost, as options of
  `Agents.Ledger`, and `god` where the socket for the owner's orders is, if anywhere.
  """
  def children(key, gateway, accounts, options \\ []) do
    tools = [key: key, gateway: gateway, accounts: accounts]
    count = Keyword.get(options, :players, 0)
    parties = options[:parties]
    names = if parties, do: Agents.Hunting.Parties.names() ++ names(), else: names()

    [
      {Registry, keys: :unique, name: Agents.Names},
      {Finch, name: Agents.Http},
      {Task.Supervisor, name: Agents.Tasks}
    ] ++
      if(gateway == nil, do: [{Agents.Ledger, options |> Keyword.fetch!(:model) |> ledger()}], else: []) ++
      [
        {Agents.Guide, options},
        {Agents.Link, key: key, gateway: gateway, names: names},
        {Agents.Body, name: Agents.Friar.name()},
        {Agents.Friar, tools},
        {Agents.Players, tools ++ Keyword.take(options, [:hour]) ++ [count: count]},
        if(options[:site],
          do: {Agents.Site.Stage, companions: [Agents.Friar.name() | names -- names()] |> Enum.map(&String.downcase/1)},
          else: {Agents.Audience, key: key, gateway: gateway, names: names, count: count}
        ),
        Agents.Bodies
      ] ++
      if(parties, do: hunting(tools ++ parties), else: []) ++
      if(options[:mcp], do: [{Agents.Mcp.Supervisor, options[:mcp]}], else: []) ++
      if(options[:god], do: [{Agents.God, options[:god]}], else: [])
  end

  # Without the key the characters go on by rule and in silence.
  defp ledger(model), do: Keyword.take(model, [:budget, :file, :today]) ++ [key: File.exists?(model[:key_file] || "")]

  # They fall together: the parties find each other again from what is on the disk.
  defp hunting(options) do
    [
      {DynamicSupervisor, name: Agents.Hunting.Bands, strategy: :one_for_one},
      {Agents.Hunting.Parties, options}
    ]
  end

  # Everybody who is played here and never by the gateway.
  defp names, do: [Agents.Friar.name() | Agents.Cast.names()]
end
