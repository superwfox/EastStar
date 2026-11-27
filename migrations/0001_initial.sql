CREATE TABLE players (
  uid TEXT PRIMARY KEY,
  username TEXT NOT NULL,
  token_hash TEXT NOT NULL,
  token_expires INTEGER NOT NULL
) STRICT;

CREATE TABLE server_runs (
  server_id TEXT PRIMARY KEY,
  boot_id TEXT NOT NULL,
  address TEXT NOT NULL,
  port INTEGER NOT NULL,
  generation INTEGER NOT NULL,
  name TEXT NOT NULL,
  description TEXT NOT NULL,
  map TEXT NOT NULL,
  playlist TEXT NOT NULL,
  max_players INTEGER NOT NULL,
  password_hash TEXT NOT NULL,
  mods TEXT NOT NULL,
  started_at INTEGER NOT NULL,
  stopped_at INTEGER
) STRICT;

CREATE TABLE server_boots (
  generation INTEGER PRIMARY KEY,
  server_id TEXT NOT NULL,
  boot_id TEXT NOT NULL,
  UNIQUE (server_id, boot_id)
) STRICT;

CREATE TABLE joins (
  ticket TEXT PRIMARY KEY,
  uid TEXT NOT NULL REFERENCES players(uid),
  server_id TEXT NOT NULL,
  boot_id TEXT NOT NULL,
  state TEXT NOT NULL CHECK (state IN ('pending', 'preparing', 'ready', 'active', 'rejected', 'closed')),
  expires INTEGER NOT NULL,
  reject_reason TEXT NOT NULL DEFAULT '',
  last_seq INTEGER NOT NULL DEFAULT 0,
  last_hash TEXT NOT NULL DEFAULT ''
) STRICT;

CREATE UNIQUE INDEX one_join_per_player ON joins (uid)
  WHERE state IN ('pending', 'preparing', 'ready', 'active');
CREATE INDEX joins_by_expiry ON joins (expires);
CREATE INDEX joins_by_server ON joins (server_id, boot_id);

CREATE TABLE saves (
  uid TEXT PRIMARY KEY REFERENCES players(uid),
  data BLOB NOT NULL,
  saved_at INTEGER NOT NULL
) STRICT;
