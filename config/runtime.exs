import Config

if config_env() != :test do
  number = fn name, default -> String.to_integer(System.get_env(name, default)) end

  config :canary_edge,
    port: number.("EDGE_PORT", "8751"),
    key_file: System.fetch_env!("EDGE_KEY_FILE"),
    world_name: System.fetch_env!("EDGE_WORLD_NAME"),
    motd: System.get_env("EDGE_MOTD", ""),
    language: System.get_env("EDGE_LANGUAGE", "en"),
    game_port: number.("EDGE_GAME_PORT", "7372"),
    password_checks: number.("EDGE_PASSWORD_CHECKS", "1"),
    # Sign-up and login of the website, too. Off: somebody else answers those.
    site: System.get_env("EDGE_SITE", "0") == "1",
    argon2: System.get_env("EDGE_ARGON2", "m=65536,t=2,p=2"),
    database: [
      socket: System.fetch_env!("EDGE_DATABASE_SOCKET"),
      username: System.fetch_env!("EDGE_DATABASE_USER"),
      database: System.get_env("EDGE_DATABASE", "canary")
    ]
end
