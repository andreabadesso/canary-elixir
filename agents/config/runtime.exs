import Config

if config_env() != :test do
  config :canary_agents,
    port: String.to_integer(System.get_env("AGENTS_BRIDGE_PORT", "8749")),
    key_file: System.fetch_env!("AGENTS_BRIDGE_KEY_FILE"),
    # "none" when this service does everything the gateway did. Then it answers the website,
    # asks the language model itself and takes the orders of the owner.
    gateway:
      with(
        "none" <- System.get_env("AGENTS_GATEWAY_URL", "http://127.0.0.1:8750"),
        do: nil
      ),
    model: [
      url: System.get_env("OPENROUTER_BASE_URL", "https://openrouter.ai/api/v1"),
      name: System.get_env("PLAYERS_MODEL", "openai/gpt-6-luna"),
      # The key itself is never in the environment.
      key_file: System.get_env("AGENTS_MODEL_KEY_FILE"),
      budget: System.get_env("PLAYERS_BUDGET_USD", "1") |> Float.parse() |> elem(0),
      file: System.get_env("PLAYERS_STATE_FILE")
    ],
    god: System.get_env("GOD_SOCKET"),
    atlas: System.fetch_env!("AGENTS_ATLAS"),
    # Agents with a token of their own play at /mcp. Off: the gateway's own is the one in use.
    mcp: System.get_env("AGENTS_MCP", "0") == "1",
    # The website asks here what happens in the world, and nobody tells the gateway about it.
    site: System.get_env("AGENTS_SITE", "0") == "1",
    # Where the characters they play are remembered over a restart.
    mcp_file: System.get_env("AGENTS_MCP_FILE"),
    # Where the sandbox for their routines listens, see gateway/src/runner.ts.
    routines: System.get_env("AGENTS_ROUTINES_SOCKET"),
    players: String.to_integer(System.get_env("PLAYERS_COUNT", "0")),
    # Where a new build is handed over, see Agents.Upgrade.
    upgrades: System.get_env("AGENTS_UPGRADE_SOCKET"),
    # Only builds from there are taken: it has to be a place where nobody can change them.
    builds: System.get_env("AGENTS_UPGRADE_BUILDS", "/nix/store"),
    # Companions are hired here only when there is a file to keep the parties in.
    parties: if(file = System.get_env("PARTY_STATE_FILE"), do: [file: file, diary: System.get_env("PARTY_DIARY_FILE")]),
    database: [
      socket: System.fetch_env!("AGENTS_DATABASE_SOCKET"),
      username: System.fetch_env!("AGENTS_DATABASE_USER"),
      database: System.get_env("AGENTS_DATABASE", "canary")
    ]
end
