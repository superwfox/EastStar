ALTER TABLE server_status_probes ADD COLUMN claimed_at INTEGER;

CREATE INDEX server_status_probes_confirmed_by_run ON server_status_probes(server_id, boot_id, scheduled_at DESC)
  WHERE confirmed_at IS NOT NULL;
