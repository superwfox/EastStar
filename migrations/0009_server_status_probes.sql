CREATE TABLE server_probe_schedule (
  id INTEGER PRIMARY KEY CHECK (id = 1),
  scheduled_at INTEGER NOT NULL
) STRICT;

CREATE TABLE server_status_probes (
  challenge TEXT PRIMARY KEY,
  server_id TEXT NOT NULL,
  boot_id TEXT NOT NULL,
  scheduled_at INTEGER NOT NULL,
  expires_at INTEGER NOT NULL,
  dispatched_at INTEGER,
  confirmed_at INTEGER,
  UNIQUE (server_id, scheduled_at)
) STRICT;

CREATE INDEX server_status_probes_by_run ON server_status_probes(server_id, boot_id, scheduled_at DESC);
CREATE INDEX server_status_probes_by_schedule ON server_status_probes(scheduled_at);
