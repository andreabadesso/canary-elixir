-- What the service in agents/ may do on top of agents.sql once it serves /mcp: find the
-- account of a token, tell its characters apart, and keep the notes and routines of any agent. It
-- still reads no password, and makes or deletes no token.
-- Apply it after agents.sql, which first takes all rights away.
GRANT SELECT (id, account_id, token_hash), UPDATE (last_used_at) ON canary.agent_tokens TO 'canary-agents'@'localhost';
GRANT SELECT (level, vocation, account_id) ON canary.players TO 'canary-agents'@'localhost';
GRANT SELECT, INSERT, UPDATE, DELETE ON canary.agent_notes TO 'canary-agents'@'localhost';
GRANT SELECT, INSERT, UPDATE, DELETE ON canary.agent_routines TO 'canary-agents'@'localhost';
