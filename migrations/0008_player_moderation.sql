CREATE TABLE player_reports_autoincrement (
  id INTEGER PRIMARY KEY AUTOINCREMENT,
  server_id TEXT NOT NULL,
  boot_id TEXT NOT NULL,
  reporter_uid TEXT NOT NULL REFERENCES players(uid),
  target_uid TEXT NOT NULL REFERENCES players(uid),
  map TEXT NOT NULL,
  reason TEXT NOT NULL,
  created_at INTEGER NOT NULL,
  reporter_name TEXT NOT NULL DEFAULT '',
  target_name TEXT NOT NULL DEFAULT ''
) STRICT;

INSERT INTO player_reports_autoincrement
  (id, server_id, boot_id, reporter_uid, target_uid, map, reason, created_at, reporter_name, target_name)
SELECT id, server_id, boot_id, reporter_uid, target_uid, map, reason, created_at, reporter_name, target_name
FROM player_reports;

DROP TABLE player_reports;
ALTER TABLE player_reports_autoincrement RENAME TO player_reports;

CREATE INDEX player_reports_by_reporter ON player_reports(reporter_uid, created_at DESC);
CREATE INDEX player_reports_by_target ON player_reports(target_uid, created_at DESC);
CREATE INDEX player_reports_by_target_id ON player_reports(target_uid, id DESC);

ALTER TABLE report_snapshot_state ADD COLUMN revision INTEGER NOT NULL DEFAULT 0;

CREATE TABLE player_bans (
  id INTEGER PRIMARY KEY AUTOINCREMENT,
  uid TEXT NOT NULL UNIQUE REFERENCES players(uid),
  player_name TEXT NOT NULL
) STRICT;
