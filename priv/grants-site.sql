-- What the login service in edge/ may do on top of its own rights once it answers the
-- website's sign-up and login: make an account, find one by its name, and give out tokens,
-- of which it keeps the hash and reads nothing back but whose they are.
GRANT SELECT (name), INSERT (name, password, email, creation) ON canary.accounts TO 'canary-edge'@'localhost';
-- There are no rights to delete by column.
GRANT SELECT (id, account_id), INSERT (account_id, token_hash, created_at), DELETE ON canary.agent_tokens TO 'canary-edge'@'localhost';
