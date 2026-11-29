CREATE TABLE site_oauth_attempts (
  state_hash TEXT PRIMARY KEY,
  browser_hash TEXT NOT NULL,
  verifier TEXT NOT NULL,
  expires INTEGER NOT NULL
) STRICT;

CREATE INDEX site_oauth_expiry ON site_oauth_attempts (expires);

CREATE TABLE site_sessions (
  token_hash TEXT PRIMARY KEY,
  github_id TEXT NOT NULL,
  login TEXT NOT NULL,
  expires INTEGER NOT NULL
) STRICT;

CREATE INDEX site_sessions_expiry ON site_sessions (expires);

CREATE TABLE server_applications (
  id TEXT PRIMARY KEY,
  github_id TEXT NOT NULL,
  login TEXT NOT NULL,
  type TEXT NOT NULL CHECK (type IN ('casual', 'formal')),
  host TEXT NOT NULL,
  port INTEGER NOT NULL CHECK (port BETWEEN 1 AND 65535),
  name TEXT NOT NULL,
  description TEXT NOT NULL DEFAULT '',
  qq TEXT NOT NULL DEFAULT '',
  status TEXT NOT NULL CHECK (status IN ('pending', 'approved', 'rejected', 'withdrawn')),
  revision INTEGER NOT NULL DEFAULT 1,
  created_at INTEGER NOT NULL,
  updated_at INTEGER NOT NULL,
  reviewed_by TEXT,
  reviewed_at INTEGER
) STRICT;

CREATE UNIQUE INDEX managed_approved_endpoint ON server_applications (host, port) WHERE status = 'approved';
CREATE UNIQUE INDEX managed_pending_endpoint ON server_applications (github_id, host, port) WHERE status = 'pending';
CREATE INDEX managed_by_owner ON server_applications (github_id, created_at);
CREATE INDEX managed_review_queue ON server_applications (status, created_at);
