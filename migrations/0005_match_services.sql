CREATE TABLE ttdm_upload_limits (
  server_id TEXT PRIMARY KEY,
  newest INTEGER NOT NULL,
  previous INTEGER NOT NULL DEFAULT 0,
  oldest INTEGER NOT NULL DEFAULT 0
) STRICT;

CREATE TABLE player_reports (
  id INTEGER PRIMARY KEY,
  server_id TEXT NOT NULL,
  boot_id TEXT NOT NULL,
  reporter_uid TEXT NOT NULL REFERENCES players(uid),
  target_uid TEXT NOT NULL REFERENCES players(uid),
  map TEXT NOT NULL,
  reason TEXT NOT NULL,
  created_at INTEGER NOT NULL
) STRICT;
CREATE INDEX player_reports_by_reporter ON player_reports(reporter_uid, created_at DESC);
