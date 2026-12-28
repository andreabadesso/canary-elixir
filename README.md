# canary-elixir

An experiment in moving a [Canary](https://github.com/opentibiabr/canary) game server to Elixir one piece at a time, while people keep playing on it.

Canary is about 180,000 lines of C++ with some 500,000 lines of Lua on top. We are not rewriting that in one go. The plan is a [strangler fig](https://martinfowler.com/bliki/StranglerFigApplication.html): an Elixir service stands in front of the C++ world, takes over one responsibility after another, and the world does less each time. Every step has to work by itself, and has to be easy to undo.

## Where it stands

| Piece | Who does it | State |
|---|---|---|
| Checking passwords, character list | Elixir | works, in this repository |
| One supervised process per browser connection | Elixir | works, in this repository |
| Telling clients when the world restarts and is back | Elixir | works, in this repository |
| Characters controlled by programs instead of people | TypeScript today | being ported |
| Chat, guilds, ranking, market | C++ | planned |
| Map, movement, combat, Lua scripts | C++ | staying there for now, maybe for good |

This is early. It has been tested against a private Canary world, with real browser clients on a computer and an emulated phone. It has not run in production yet.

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

1. The client asks for the character list, in the game's own protocol (RSA, XTEA, protocol 1525). The service checks the password and answers as the world would, with a random session in place of the credentials.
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

You need Elixir 1.18, a C compiler for Argon2, a MariaDB that Canary already uses, and a browser client that speaks protocol 1525 over WebSocket, such as [OTClient](https://github.com/opentibiabr/otclient) built for the web.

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

## Known limits

- Protocol 1525 only.
- One world, and every account is shown as premium.
- `/ws/7371` and `/ws/7372` are fixed, whatever ports Canary uses.
- Sessions live in memory. When the service restarts, clients have to log in again.
- Canary's public `key.pem` is the same for everybody. Use TLS in front, and consider a key of your own.

## Contributing

Issues and pull requests are welcome, above all from people who run a Canary server and know where it hurts. Run `mix format` and `mix test` before you send one.

## License

GPL-2.0, like Canary. This project is not affiliated with OpenTibiaBR or CipSoft. Tibia is a trademark of CipSoft GmbH. No game files are included.
