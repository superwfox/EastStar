DROP TRIGGER enqueue_registry_issue;
DROP TRIGGER update_registry_issue;

CREATE TABLE registry_issue_notifications_next (
  application_id TEXT PRIMARY KEY,
  issue_number INTEGER,
  delivered_status TEXT,
  attempts INTEGER NOT NULL DEFAULT 0,
  retry_at INTEGER NOT NULL DEFAULT 0,
  lease_until INTEGER NOT NULL DEFAULT 0,
  lease_token TEXT,
  created_at INTEGER NOT NULL
) STRICT;

INSERT INTO registry_issue_notifications_next
SELECT notice.application_id, notice.issue_number, notice.delivered_status, notice.attempts,
  notice.retry_at, notice.lease_until, notice.lease_token, app.created_at
FROM registry_issue_notifications AS notice
JOIN server_applications AS app ON app.id = notice.application_id;

DROP TABLE registry_issue_notifications;
ALTER TABLE registry_issue_notifications_next RENAME TO registry_issue_notifications;

CREATE TRIGGER enqueue_registry_issue AFTER INSERT ON server_applications
WHEN NEW.status = 'pending'
BEGIN
  INSERT INTO registry_issue_notifications (application_id, created_at) VALUES (NEW.id, NEW.created_at);
END;

CREATE TRIGGER update_registry_issue AFTER UPDATE OF status ON server_applications
WHEN OLD.status <> NEW.status
BEGIN
  UPDATE registry_issue_notifications SET retry_at = 0 WHERE application_id = NEW.id;
END;

CREATE TRIGGER settle_deleted_registry_issue AFTER DELETE ON server_applications
BEGIN
  DELETE FROM registry_issue_notifications
    WHERE application_id = OLD.id AND (attempts = 0 OR delivered_status = 'withdrawn');
  UPDATE registry_issue_notifications SET retry_at = 0 WHERE application_id = OLD.id;
END;

DELETE FROM server_applications WHERE status = 'withdrawn';
