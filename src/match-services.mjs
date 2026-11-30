import { fail, json, now, query, readBody } from './runtime.mjs';

export async function authorizeTtdmUpload(db, server) {
  const timestamp = now();
  const allowed = await query(db, `INSERT INTO ttdm_upload_limits (server_id, newest) VALUES (?, ?)
    ON CONFLICT(server_id) DO UPDATE SET oldest = previous, previous = newest, newest = excluded.newest
    WHERE oldest <= ? RETURNING server_id`, server.id, timestamp, timestamp - 600).first();
  if (!allowed) fail(429, 'RATE_LIMITED', 'The server has reached its TTDM upload limit');
  return json({ success: true });
}

export async function submitPlayerReport(request, db, server, uidOf) {
  let body;
  try {
    body = JSON.parse(await (await readBody(request, 2048)).text());
  } catch (error) {
    if (error instanceof SyntaxError) fail(400, 'BAD_REQUEST', 'Invalid report JSON');
    throw error;
  }
  if (typeof body?.reporter !== 'string' || typeof body?.target !== 'string') {
    fail(400, 'BAD_REQUEST', 'Invalid report accounts');
  }
  const reporter = uidOf(body.reporter);
  const target = uidOf(body.target);
  const reason = typeof body.reason === 'string' ? body.reason.trim() : '';
  if (reporter === target || reason.replace(/\s/gu, '').length < 5 || reason.length > 300 ||
      !/\p{L}/u.test(reason) || /[\x00-\x1f\x7f]/.test(reason)) {
    fail(400, 'BAD_REQUEST', 'A report needs another player and a reason of 5–300 characters');
  }
  const timestamp = now();
  const row = await query(db, `INSERT INTO player_reports
    (server_id, boot_id, reporter_uid, target_uid, reporter_name, target_name, map, reason, created_at)
    SELECT run.server_id, run.boot_id, reporter.uid, target.uid, reporter.username, target.username, run.map, ?, ?
    FROM server_runs AS run JOIN players AS reporter ON reporter.uid = ? JOIN players AS target ON target.uid = ?
    WHERE run.server_id = ? AND run.boot_id = ? AND run.stopped_at IS NULL
    AND EXISTS (SELECT 1 FROM joins WHERE uid = ? AND server_id = ? AND boot_id = ? AND state = 'active')
    AND EXISTS (SELECT 1 FROM joins WHERE uid = ? AND server_id = ? AND boot_id = ? AND state = 'active')
    AND NOT EXISTS (SELECT 1 FROM player_reports WHERE reporter_uid = ? AND created_at > ?)
    RETURNING id`, reason, timestamp, reporter, target, server.id, server.boot,
    reporter, server.id, server.boot, target, server.id, server.boot, reporter, timestamp - 30).first();
  if (!row) fail(409, 'REPORT_UNAVAILABLE', 'Both players must be in the match. Wait 30 seconds between reports');
  return json({ success: true, id: row.id }, 201);
}

export async function listPlayerReports(db, cursor) {
  const before = cursor == null ? Number.MAX_SAFE_INTEGER : Number(cursor);
  if (!Number.isSafeInteger(before) || before < 1) fail(400, 'bad_request');
  const { results } = await query(db, `SELECT id, server_id, reporter_name, target_name, map, reason, created_at
    FROM player_reports WHERE id < ? ORDER BY id DESC LIMIT 26`, before).all();
  const reports = results.slice(0, 25);
  return json({ reports, next: results.length > 25 ? reports.at(-1).id : null });
}
