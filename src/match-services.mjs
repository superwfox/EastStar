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

export async function refreshReportSnapshot(db) {
  await db.batch([
    db.prepare(`INSERT INTO report_snapshot_groups (target_uid, latest_id, report_count)
      SELECT target_uid, MAX(id), COUNT(*) FROM player_reports
      WHERE id > (SELECT through_id FROM report_snapshot_state WHERE id = 1)
      GROUP BY target_uid
      ON CONFLICT(target_uid) DO UPDATE SET latest_id = excluded.latest_id,
        report_count = report_snapshot_groups.report_count + excluded.report_count`),
    query(db, `UPDATE report_snapshot_state SET
      through_id = MAX(through_id, COALESCE((SELECT MAX(id) FROM player_reports), 0)),
      refreshed_at = ?, revision = revision + 1 WHERE id = 1`, now())
  ]);
  return json({ success: true });
}

const snapshotGroupLimit = 24;
export const banReason = 'This player is banned from EastStar servers';

export async function readReportSnapshot(request, db, params, reviewer = false) {
  const before = params.has('before') ? Number(params.get('before')) : Number.MAX_SAFE_INTEGER;
  const view = params.get('view') ?? 'reported';
  if (!Number.isSafeInteger(before) || before < 1 || !['reported', 'banned'].includes(view)) fail(400, 'bad_request');

  const pageSql = view === 'banned' ? `SELECT b.id AS cursor, b.uid AS target_uid,
    g.latest_id, COALESCE(g.report_count, 0) AS report_count, b.player_name AS target_name
    FROM player_bans AS b LEFT JOIN report_snapshot_groups AS g ON g.target_uid = b.uid
    WHERE b.id < ? ORDER BY b.id DESC LIMIT ?` : `SELECT g.latest_id AS cursor,
    g.target_uid, g.latest_id, g.report_count, latest.target_name
    FROM report_snapshot_groups AS g JOIN player_reports AS latest ON latest.id = g.latest_id
    WHERE g.latest_id < ? AND NOT EXISTS (SELECT 1 FROM player_bans WHERE uid = g.target_uid)
    ORDER BY g.latest_id DESC LIMIT ?`;
  const statements = [
    db.prepare('SELECT revision, refreshed_at FROM report_snapshot_state WHERE id = 1'),
    query(db, pageSql, before, snapshotGroupLimit + 1)
  ];
  if (reviewer) statements.push(query(db, `WITH page AS (${pageSql})
    SELECT r.target_uid, r.id, r.reporter_name, r.reason, r.created_at, r.server_id, r.map
    FROM page JOIN player_reports AS r ON r.target_uid = page.target_uid AND r.id <= page.latest_id
    ORDER BY r.id DESC`, before, snapshotGroupLimit));

  const [state, entries, details] = await db.batch(statements);
  const snapshot = state.results[0];
  const etag = `"reports-${view}-${before}-${snapshot.revision}"`;
  const headers = { 'Cache-Control': 'public, no-cache', ETag: etag };
  if (!reviewer && request.headers.get('If-None-Match')?.split(',').some(value => value.trim() === etag)) {
    return new Response(null, { status: 304, headers });
  }

  const reports = new Map();
  for (const { target_uid, ...record } of details?.results ?? []) {
    if (!reports.has(target_uid)) reports.set(target_uid, []);
    reports.get(target_uid).push(record);
  }
  const rows = entries.results.slice(0, snapshotGroupLimit);
  const payload = {
    groups: rows.map(({ target_name, report_count, target_uid }) => reviewer
      ? { target_name, report_count, target_uid, records: reports.get(target_uid) ?? [] }
      : { target_name, report_count }),
    next: entries.results.length > snapshotGroupLimit ? rows.at(-1).cursor : null,
    refreshedAt: snapshot.refreshed_at
  };
  return reviewer ? json(payload) : Response.json(payload, { headers });
}

function reviseReportSnapshot(db) {
  return db.prepare('UPDATE report_snapshot_state SET revision = revision + 1 WHERE id = 1');
}

export async function deletePlayerReport(db, id) {
  if (!Number.isSafeInteger(id) || id < 1) fail(400, 'bad_request');
  const [, , deleted] = await db.batch([
    query(db, `UPDATE report_snapshot_groups AS g SET report_count = report_count - 1,
      latest_id = COALESCE((
        SELECT MAX(id) FROM player_reports WHERE target_uid = g.target_uid AND id <= g.latest_id AND id <> ?
      ), latest_id)
      WHERE target_uid = (SELECT target_uid FROM player_reports WHERE id = ?) AND latest_id >= ?
      AND NOT EXISTS (SELECT 1 FROM player_bans WHERE uid = g.target_uid)`, id, id, id),
    db.prepare('DELETE FROM report_snapshot_groups WHERE report_count = 0'),
    query(db, `DELETE FROM player_reports WHERE id = ?
      AND NOT EXISTS (SELECT 1 FROM player_bans WHERE uid = player_reports.target_uid)`, id),
    reviseReportSnapshot(db)
  ]);
  if (!deleted.meta.changes) fail(404, 'moderation_missing');
  return json({ success: true });
}

export async function findModerationPlayers(db, term) {
  const search = term?.trim();
  if (!search || search.length > 80) fail(400, 'bad_request');
  const { results } = await query(db, `SELECT p.uid, p.username, b.id IS NOT NULL AS banned
    FROM players AS p LEFT JOIN player_bans AS b ON b.uid = p.uid
    WHERE p.uid = ? OR instr(lower(p.username), lower(?)) > 0
    ORDER BY p.uid = ? DESC, lower(p.username) = lower(?) DESC, p.username COLLATE NOCASE, p.uid
    LIMIT 20`, search, search, search, search).all();
  return json({ players: results });
}

export async function setPlayerBan(db, uid, banned) {
  if (typeof uid !== 'string' || !/^[1-9][0-9]{0,19}$/.test(uid) || typeof banned !== 'boolean') {
    fail(400, 'bad_request');
  }
  const change = banned ? query(db, `INSERT OR IGNORE INTO player_bans (uid, player_name)
    SELECT uid, username FROM players WHERE uid = ?`, uid) : query(db, 'DELETE FROM player_bans WHERE uid = ?', uid);
  const statements = [query(db, 'SELECT uid FROM players WHERE uid = ?', uid), change];
  if (banned) statements.push(query(db, `UPDATE joins SET state = 'rejected', reject_reason = ?
    WHERE uid = ? AND state IN ('pending', 'preparing', 'ready')`, banReason, uid));
  statements.push(reviseReportSnapshot(db));
  const [player] = await db.batch(statements);
  if (!player.results.length) fail(404, 'moderation_missing');
  return json({ success: true });
}
