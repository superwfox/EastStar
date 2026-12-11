-- Keep the receipt ID to make network retries harmless and preserve inbox cursors.
CREATE TABLE player_commendation_revocations (
  id TEXT PRIMARY KEY,
  match_id TEXT NOT NULL,
  from_uid TEXT NOT NULL,
  to_uid TEXT NOT NULL,
  created_at INTEGER NOT NULL
) STRICT;
