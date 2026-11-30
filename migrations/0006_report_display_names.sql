ALTER TABLE player_reports ADD COLUMN reporter_name TEXT NOT NULL DEFAULT '';
ALTER TABLE player_reports ADD COLUMN target_name TEXT NOT NULL DEFAULT '';

UPDATE player_reports SET
  reporter_name = COALESCE((SELECT username FROM players WHERE uid = reporter_uid), ''),
  target_name = COALESCE((SELECT username FROM players WHERE uid = target_uid), '');

CREATE INDEX player_reports_by_target ON player_reports(target_uid, created_at DESC);
