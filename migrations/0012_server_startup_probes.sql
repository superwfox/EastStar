CREATE TABLE server_startup_probes (
  server_id TEXT PRIMARY KEY,
  boot_id TEXT NOT NULL,
  challenge TEXT NOT NULL UNIQUE,
  expires_at INTEGER NOT NULL,
  claimed_at INTEGER,
  dispatched_at INTEGER,
  confirmed_at INTEGER
) STRICT;

CREATE INDEX server_startup_probes_pending ON server_startup_probes(expires_at) WHERE claimed_at IS NULL;
