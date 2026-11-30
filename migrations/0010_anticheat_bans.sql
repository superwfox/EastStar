CREATE TABLE anticheat_bans (
  server_id TEXT NOT NULL,
  boot_id TEXT NOT NULL,
  round_id TEXT NOT NULL,
  target_uid TEXT NOT NULL REFERENCES players(uid),
  player_name TEXT NOT NULL,
  map TEXT NOT NULL,
  kind TEXT NOT NULL CHECK (kind IN ('silent', 'snap', 'tracking')),
  report_id INTEGER UNIQUE,
  warned_at INTEGER NOT NULL,
  created_at INTEGER NOT NULL,
  evidence TEXT NOT NULL,
  ban_id INTEGER,
  PRIMARY KEY (server_id, boot_id, round_id, target_uid)
) STRICT;

CREATE INDEX anticheat_bans_by_player ON anticheat_bans(target_uid, created_at DESC);
