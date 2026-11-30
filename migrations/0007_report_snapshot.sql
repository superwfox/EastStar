CREATE TABLE report_snapshot_state (
  id INTEGER PRIMARY KEY CHECK (id = 1),
  through_id INTEGER NOT NULL DEFAULT 0,
  refreshed_at INTEGER
) STRICT;

INSERT INTO report_snapshot_state (id) VALUES (1);

CREATE TABLE report_snapshot_groups (
  target_uid TEXT PRIMARY KEY,
  group_id TEXT NOT NULL UNIQUE DEFAULT (lower(hex(randomblob(12)))),
  latest_id INTEGER NOT NULL UNIQUE,
  report_count INTEGER NOT NULL
) STRICT;

CREATE INDEX player_reports_by_target_id ON player_reports(target_uid, id DESC);
