-- What the service in agents/ may do: make a character, dress one, and keep the memories
-- of the synthetic players. It can read or change no password, move no character to
-- another account, and read nobody else's notes.
CREATE USER IF NOT EXISTS 'canary-agents'@'localhost' IDENTIFIED VIA unix_socket;
-- Rights that an earlier version of this file gave and this one does not.
REVOKE ALL PRIVILEGES, GRANT OPTION FROM 'canary-agents'@'localhost';
GRANT SELECT (id, name), INSERT (name, password, email, creation) ON canary.accounts TO 'canary-agents'@'localhost';
GRANT SELECT (id, name, deletion),
  INSERT (name, group_id, account_id, level, vocation, town_id, sex, looktype, lookhead, lookbody, looklegs, lookfeet, conditions, health, healthmax,
    mana, manamax, experience, cap, balance, skill_fist, skill_club, skill_sword, skill_axe, skill_dist, skill_shielding, maglevel),
  UPDATE (vocation, level, experience, health, healthmax, mana, manamax, cap, maglevel, manaspent, skill_fist, skill_club, skill_sword, skill_axe,
    skill_dist, skill_shielding, stamina, soul, skull, skulltime, conditions, blessings1, blessings2, blessings3, blessings4, blessings5,
    blessings6, blessings7, blessings8, posx, posy, posz)
  ON canary.players TO 'canary-agents'@'localhost';
-- The notes of agents of real people are in the same table. A database of its own for the
-- view, because whoever may do anything in `canary` could change what it shows.
CREATE DATABASE IF NOT EXISTS canary_agents;
CREATE OR REPLACE SQL SECURITY DEFINER VIEW canary_agents.memories AS
  SELECT player_id, topic, body, updated_at FROM canary.agent_notes
  WHERE topic = 'life' AND player_id IN (
    SELECT p.id FROM canary.players p JOIN canary.accounts a ON a.id = p.account_id WHERE a.name LIKE 'sintetico-%' AND a.email LIKE '%@agents')
  WITH CHECK OPTION;
GRANT SELECT, INSERT, UPDATE ON canary_agents.memories TO 'canary-agents'@'localhost';
