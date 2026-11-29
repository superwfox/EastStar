CREATE TABLE registry_issue_notifications (
  application_id TEXT PRIMARY KEY REFERENCES server_applications(id),
  issue_number INTEGER,
  delivered_status TEXT,
  attempts INTEGER NOT NULL DEFAULT 0,
  retry_at INTEGER NOT NULL DEFAULT 0,
  lease_until INTEGER NOT NULL DEFAULT 0,
  lease_token TEXT
) STRICT;

CREATE TRIGGER enqueue_registry_issue AFTER INSERT ON server_applications
WHEN NEW.status = 'pending'
BEGIN
  INSERT INTO registry_issue_notifications (application_id) VALUES (NEW.id);
END;

CREATE TRIGGER update_registry_issue AFTER UPDATE OF status ON server_applications
WHEN OLD.status <> NEW.status
BEGIN
  UPDATE registry_issue_notifications SET retry_at = 0 WHERE application_id = NEW.id;
END;
