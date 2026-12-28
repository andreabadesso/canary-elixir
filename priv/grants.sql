-- Everything the service may do in the game's database. It logs in as its own
-- Unix user, through the socket, so there is no password to keep.
CREATE USER IF NOT EXISTS 'canary-edge'@'localhost' IDENTIFIED VIA unix_socket;
GRANT SELECT (id, email, password) ON canary.accounts TO 'canary-edge'@'localhost';
GRANT SELECT (name, account_id, deletion) ON canary.players TO 'canary-edge'@'localhost';
GRANT SELECT ON canary.server_config TO 'canary-edge'@'localhost';
GRANT SELECT, INSERT, DELETE ON canary.account_sessions TO 'canary-edge'@'localhost';
