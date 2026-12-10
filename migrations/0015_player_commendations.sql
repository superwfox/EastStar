CREATE TABLE player_commendations (
  id TEXT PRIMARY KEY,
  match_id TEXT NOT NULL,
  map_name TEXT NOT NULL,
  from_uid TEXT NOT NULL REFERENCES players(uid),
  from_name TEXT NOT NULL,
  to_uid TEXT NOT NULL REFERENCES players(uid),
  credits INTEGER NOT NULL DEFAULT 200 CHECK (credits = 200),
  created_at INTEGER NOT NULL,
  claimed_at INTEGER,
  UNIQUE (match_id, from_uid)
) STRICT;

CREATE INDEX player_commendations_inbox ON player_commendations (to_uid, claimed_at, created_at DESC);

CREATE INDEX player_commendations_recent ON player_commendations (to_uid, created_at DESC, id DESC);

ALTER TABLE saves ADD COLUMN commendation_credits INTEGER NOT NULL DEFAULT 0;
