-- Gateway tables. They live in the game database next to the stock schema.
CREATE TABLE IF NOT EXISTS agent_tokens (
  id INT AUTO_INCREMENT PRIMARY KEY,
  account_id INT UNSIGNED NOT NULL,
  token_hash CHAR(64) NOT NULL UNIQUE,
  created_at BIGINT NOT NULL,
  last_used_at BIGINT NOT NULL DEFAULT 0,
  KEY (account_id)
) ENGINE=InnoDB;
CREATE TABLE IF NOT EXISTS agent_routines (
  id INT AUTO_INCREMENT PRIMARY KEY,
  player_id INT NOT NULL,
  name VARCHAR(64) NOT NULL,
  description VARCHAR(500) NOT NULL DEFAULT '',
  source MEDIUMTEXT NOT NULL,
  autostart TINYINT(1) NOT NULL DEFAULT 0,
  updated_at BIGINT NOT NULL,
  UNIQUE KEY (player_id, name)
) ENGINE=InnoDB;
CREATE TABLE IF NOT EXISTS agent_notes (
  player_id INT NOT NULL,
  topic VARCHAR(80) NOT NULL,
  body TEXT NOT NULL,
  updated_at BIGINT NOT NULL,
  PRIMARY KEY (player_id, topic)
) ENGINE=InnoDB;
