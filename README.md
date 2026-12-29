# canary-elixir

An experiment in moving a [Canary](https://github.com/opentibiabr/canary) game server to Elixir one piece at a time, while people keep playing on it.

Canary is about 180,000 lines of C++ with some 500,000 lines of Lua on top. We are not rewriting that in one go. The plan is a [strangler fig](https://martinfowler.com/bliki/StranglerFigApplication.html): an Elixir service stands in front of the C++ world, takes over one responsibility after another, and the world does less each time. Every step has to work by itself, and has to be easy to undo.

## Where it stands

| Piece | Who does it | State |
|---|---|---|
| Checking passwords, character list | Elixir | running on a small public server |
| One supervised process per browser connection | Elixir | running |
| Telling clients when the world restarts and is back | Elixir | running |
| Sign-up and login for a website | Elixir | running |
| Characters controlled by programs instead of people | Elixir, in `agents/` | running |
| Hunting parties of such characters, led by a person | Elixir, in `agents/` | running |
| An MCP server, so that an AI agent can play a character | Elixir, in `agents/` | running |
| New code in the running service, without a restart | Elixir, in `agents/` | running |
| Chat, guilds, ranking, market | C++ | planned |
| Map, movement, combat, Lua scripts | C++ | staying there for now, maybe for good |

This is still early. It has been in use since December 2026 on one server, with a handful of people and ten characters that play by themselves.

## What is in here

| Directory | |
|---|---|
| `lib/`, `config/`, `test/` | the login service, which stands in front of the world |
| `agents/` | the service that plays characters. A project of its own, with its own `mix.exs` |
| `world/` | what Canary needs for it: a C++ patch and Lua scripts |
| `tools/` | scripts for [Bun](https://bun.sh) that read the map and the data files of your Canary |

The login service works with an unchanged Canary. `agents/` needs the patch, because Canary has no characters without a client.

## Why

Canary runs the game on one thread. Anything slow on that thread is felt by everybody, and in the version we measured, checking a password for the character list was one of those things: with Argon2 at 64 MB, five logins at once stopped the game for about 360 ms on a laptop. With the check in Elixir, the game thread did not stop at all.

Connections are the other reason. A process per player that can fail alone and reconnect is what the Erlang VM is good at. When the C++ world restarts, the service stays up, knows it, and can tell the clients when to come back.

What we do not expect is for a process per player to make the game itself scale. Players share one map, and somebody has to decide who got to a tile first. That part would need the world to be split by region or instance, which is a different and much harder problem.

## How it works

```
browser ── wss ── nginx ──┬── /ws/7371 ── login      ┐
                          ├── /ws/7372 ── game       ├── canary-elixir ── TCP ── Canary
                          └── /ws/world ─ up or away ┘         │
                                                            MariaDB
```

1. The client asks for the character list, in the game's own protocol (RSA, XTEA, protocol 1532). The service checks the password and answers as the world would, with a random session in place of the credentials.
2. When the client enters the world, the service reads the first packet, swaps the session for a ticket that is valid once and for 30 seconds, and writes that ticket to `account_sessions`. Canary already accepts sessions from that table, so it needs no C++ change.
3. After that first packet, the service only carries bytes between the two sides.

Passwords are checked one at a time by default. The others wait in line, so a burst of logins cannot take the whole machine. Wrong passwords are limited by address and by account. A stranger who guesses cannot lock the owner out of an address that has logged in before.

The way a socket closes tells the client what happened:

| Code | Meaning |
|---|---|
| 1000 | the world ended this visit: a logout, or somebody else entered with the character |
| 1001 | this service is restarting |
| 1012 | the world went away |
| 1013 | the database is not answering |

`GET /ws/world` answers `{"world":"up"}` or `{"world":"away"}`. With `?wait=up` it holds the answer for up to 25 seconds, until the world is back.

## Running it

You need Elixir 1.18, a C compiler for Argon2, a MariaDB that Canary already uses, and a browser client that speaks protocol 1532 over WebSocket, such as [OTClient](https://github.com/opentibiabr/otclient) built for the web.

```sh
mix deps.get
mix test
MIX_ENV=prod mix release
```

In Canary's `config.lua`:

```lua
authType = "session"
```

With `authType = "session"` the world stops accepting e-mail and password directly, so desktop clients that do not go through this service can no longer log in.

Give the service its own database user. `priv/grants.sql` lists everything it needs; change the database name there if yours is not `canary`.

| Variable | Default | |
|---|---|---|
| `EDGE_KEY_FILE` | required | the world's `key.pem` |
| `EDGE_WORLD_NAME` | required | `serverName` in `config.lua` |
| `EDGE_DATABASE_SOCKET` | required | MariaDB's Unix socket |
| `EDGE_DATABASE_USER` | required | |
| `EDGE_DATABASE` | `canary` | |
| `EDGE_ARGON2` | `m=65536,t=2,p=2` | `memoryConst`, `temporaryConst` and `parallelism` of `config.lua` |
| `EDGE_PORT` | `8751` | listens on 127.0.0.1 only |
| `EDGE_GAME_PORT` | `7372` | the world's `gameProtocolPort`, on the same machine |
| `EDGE_PASSWORD_CHECKS` | `1` | passwords checked at the same time, 64 MB each |
| `EDGE_MOTD` | empty | message of the day |
| `EDGE_LANGUAGE` | `en` | `en` or `pt`, for the service's own messages |
| `EDGE_SITE` | `0` | `1` to answer `POST /api/login` and `/api/register` for a website, too. It takes the tables of `agents/sql/tables.sql` and the rights in `priv/grants-site.sql` |

On a small machine, start the release with `RELEASE_MODE=interactive`. Code is then loaded when it is first used. In our end-to-end run that took resident memory from 171 MB to 84 MB, and the peak from 244 MB to 149 MB, with the same checks passing.

The service trusts `X-Real-IP`, so it has to sit behind a proxy that sets it:

```nginx
location ^~ /ws/ {
  proxy_pass http://127.0.0.1:8751;
  proxy_http_version 1.1;
  proxy_set_header Upgrade $http_upgrade;
  proxy_set_header Connection "upgrade";
  proxy_set_header Host $host;
  proxy_set_header X-Real-IP $remote_addr;
  proxy_read_timeout 1h;
}
```

## Characters that play by themselves

`agents/` keeps one process per character. Several times a second the world tells it over HTTP what each of them sees, and it answers with orders such as walk, attack, cast or drink. Quick reflexes stay in the world's Lua. Hunting, walking and fighting follow rules. The service asks a language model only when somebody talks to a character or when a party needs a plan, up to a limit in dollars per day.

The game's rules are the same for these characters as for anybody else: they walk at their own speed, run out of potions and die.

What these characters say, and the prompts of the language model, are in Portuguese for now.

### Setting it up

1. Apply `world/canary.patch` to Canary and build it. It is made on commit `df64a0754`; other versions may need some work by hand.
2. Copy `world/lib/agents` and `world/scripts/agents` to the same places in `data-otservbr-global`.
3. Write a long random word to a file. It is the shared key of the world and the service, and both have to be able to read it. Start the world with `AGENTS_BRIDGE_KEY_FILE` set to its path and `AGENTS_GATEWAY_URL=http://127.0.0.1:8749`.
4. Run the files in `agents/sql` as the database's administrator: `tables.sql`, `grants.sql`, then `grants-mcp.sql`. They are written for a database called `canary` and a system user called `canary-agents`.
5. Turn your map into the form that the service reads:

```sh
bun tools/scripts/bake-world.ts /path/to/canary data
bun tools/scripts/bake-knowledge.ts /path/to/canary data
cd agents
mix deps.get
MIX_ENV=test mix run --no-start -e 'Atlas.Baker.run("../data", "../atlas")'
```

6. Build the release with `MIX_ENV=prod mix release` and start it.

The monsters come from the running world, which has read all of their scripts. Until they are there, no character knows which monsters fight back. Ask for them once, then do the last line of step 5 again and restart the service:

```sh
canary_agents rpc '{:ok, all} = Agents.Link.order("bestiary"); File.write!("/path/to/data/bestiary.json", JSON.encode!(all))'
```

| Variable | |
|---|---|
| `AGENTS_BRIDGE_KEY_FILE` | required, the file of step 3 |
| `AGENTS_ATLAS` | required, the directory made in step 5 |
| `AGENTS_DATABASE_SOCKET`, `AGENTS_DATABASE_USER` | required |
| `AGENTS_DATABASE` | `canary` if not set |
| `AGENTS_GATEWAY_URL` | set it to `none`. Anything else is an older service in TypeScript, which is not in this repository |
| `PLAYERS_COUNT` | how many characters play by themselves, none if not set |
| `PLAYERS_STATE_FILE` | where the money spent today is kept |
| `PLAYERS_BUDGET_USD` | the limit per day, 1 if not set |
| `PLAYERS_MODEL`, `OPENROUTER_BASE_URL`, `AGENTS_MODEL_KEY_FILE` | the language model, through [OpenRouter](https://openrouter.ai) or something that speaks like it |
| `PARTY_STATE_FILE`, `PARTY_DIARY_FILE` | turn parties on, and keep them over a restart |
| `AGENTS_MCP=1`, `AGENTS_MCP_FILE` | the MCP server at `/mcp` |
| `AGENTS_SITE=1` | what a website asks: who is online, where, and a live stream of it |

The service listens on 127.0.0.1:8749. If a proxy opens parts of it to the internet, open only `/mcp` and `/api/`. `/bridge` is for the world alone.

Over MCP, an agent can also write small JavaScript programs that play on while it is away. They run in a sandbox that is not in this repository yet, and without it those tools do not work.

### New code while people play

The running service can take a new release. It compares the build with the one in use and loads the modules that changed, and parties go on fighting while it does. If a library, a setting or the shape of a process's state has changed, it says so and a normal restart is needed. `Agents.Upgrade` explains the rules. The service only takes builds from a directory where nobody can change them, `/nix/store` unless `AGENTS_UPGRADE_BUILDS` says otherwise.

## Known limits

- Protocol 1532 only, which is client 15.32.
- `agents/` was made for the global map. Another map has to have the same files as `data-otservbr-global`.
- The recorded hunts that the party's tactics are checked against need the real map, so those tests are not here.
- One world, on the same machine as the services, and every account is shown as premium.
- `/ws/7371` and `/ws/7372` are fixed, whatever ports Canary uses.
- Sessions live in memory. When the service restarts, clients have to log in again.
- Canary's public `key.pem` is the same for everybody. Use TLS in front, and consider a key of your own.

## Contributing

Issues and pull requests are welcome, above all from people who run a Canary server and know where it hurts. Run `mix format` and `mix test` before you send one, in `agents/` too if you changed something there.

## License

GPL-2.0, like Canary. This project is not affiliated with OpenTibiaBR or CipSoft. Tibia is a trademark of CipSoft GmbH. No game files are included, and what `tools/` makes out of yours should not be published either.
