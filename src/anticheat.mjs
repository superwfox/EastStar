import { banReason } from './match-services.mjs';
import { fail, json, now, query, readBody } from './runtime.mjs';

const kinds = new Set(['silent', 'snap', 'tracking']);
const weapons = new Set(['mp_weapon_car', 'mp_weapon_r97', 'mp_weapon_alternator',
  'mp_weapon_vinson', 'mp_weapon_hemlok', 'mp_weapon_g2', 'mp_weapon_rspn101', 'mp_weapon_rspn101_og']);
const maxRoundAge = 3 * 60 * 60;

export async function enforceAimDetection(request, db, server, uidOf) {
  let body;
  try {
    body = JSON.parse(await (await readBody(request, 4096)).text());
  } catch (error) {
    if (error instanceof SyntaxError) fail(400, 'BAD_REQUEST', 'Invalid anti-cheat JSON');
    throw error;
  }
  const timestamp = now();
  const { target, match, kind, evidence, warnedAt, report } = body ?? {};
  const warned = typeof warnedAt === 'string' && /^\d{10}$/.test(warnedAt) ? Number(warnedAt) : 0;
  if (typeof target !== 'string' || typeof match !== 'string' || !/^[a-f0-9]{32}$/.test(match) ||
      !kinds.has(kind) || warned < timestamp - maxRoundAge || warned > timestamp + 15 ||
      typeof report !== 'string' || !/^[0-9]{0,16}$/.test(report) ||
      (report !== '' && (!Number.isSafeInteger(Number(report)) || Number(report) <= 0)) ||
      !Array.isArray(evidence) || evidence.length > 5 || evidence.length < (report ? 1 : 5)) {
    fail(400, 'BAD_REQUEST', 'Invalid anti-cheat evidence');
  }
  const uid = uidOf(target);
  let previous = -1000;
  const samples = evidence.map(sample => {
    const { victim, weapon, at, error, turn, tracked } = sample ?? {};
    if (typeof victim !== 'string' || uidOf(victim) === uid || !weapons.has(weapon) ||
        !Number.isInteger(at) || at < 0 || at > maxRoundAge * 1000 || at - previous < 1000 ||
        !Number.isFinite(error) || error < 0 || error > 180 || !Number.isFinite(turn) || turn < 0 || turn > 180 ||
        !Number.isFinite(tracked) || tracked < 0 || tracked > 10) {
      fail(400, 'BAD_REQUEST', 'Invalid aim observation');
    }
    previous = at;
    return { victim, weapon, at, error, turn, tracked };
  });

  const reportId = report ? Number(report) : null;
  const scope = [server.id, server.boot, match, uid];
  const caseFilter = 'server_id = ? AND boot_id = ? AND round_id = ? AND target_uid = ?';
  const outstanding = `SELECT 1 FROM anticheat_bans AS a JOIN player_bans AS b ON b.uid = a.target_uid
    WHERE a.server_id = ? AND a.boot_id = ? AND a.round_id = ? AND a.target_uid = ? AND a.ban_id IS NULL`;
  const [, , , , , outcome] = await db.batch([
    query(db, `INSERT INTO anticheat_bans
      (server_id, boot_id, round_id, target_uid, player_name, map, kind, report_id, warned_at, created_at, evidence)
      SELECT run.server_id, run.boot_id, ?, p.uid, p.username, run.map, ?, ?, ?, ?, ?
      FROM server_runs AS run JOIN players AS p ON p.uid = ?
      WHERE run.server_id = ? AND run.boot_id = ? AND run.stopped_at IS NULL
      AND EXISTS (SELECT 1 FROM joins AS j WHERE j.uid = p.uid AND j.server_id = run.server_id AND j.boot_id = run.boot_id
        AND (j.state = 'active' OR (j.state = 'closed' AND j.last_seq > 0 AND j.expires >= ?)))
      AND NOT EXISTS (SELECT 1 FROM player_bans WHERE uid = p.uid)
      AND (? IS NULL OR EXISTS (SELECT 1 FROM player_reports AS r
        WHERE r.id = ? AND r.target_uid = p.uid AND r.server_id = run.server_id AND r.boot_id = run.boot_id
        AND r.created_at >= ? AND r.created_at <= ?))
      ON CONFLICT DO NOTHING`,
      match, kind, reportId, warned, timestamp, JSON.stringify(samples), uid, server.id, server.boot, timestamp,
      reportId, reportId, warned, timestamp),
    query(db, `INSERT OR IGNORE INTO player_bans (uid, player_name)
      SELECT target_uid, player_name FROM anticheat_bans WHERE ${caseFilter} AND ban_id IS NULL`, ...scope),
    query(db, `UPDATE joins SET state = 'rejected', reject_reason = ?
      WHERE uid = ? AND state IN ('pending', 'preparing', 'ready') AND EXISTS (${outstanding})`, banReason, uid, ...scope),
    query(db, `UPDATE report_snapshot_state SET revision = revision + 1
      WHERE id = 1 AND EXISTS (${outstanding})`, ...scope),
    query(db, `UPDATE anticheat_bans SET ban_id = (SELECT id FROM player_bans WHERE uid = ?)
      WHERE ${caseFilter} AND ban_id IS NULL`, uid, ...scope),
    query(db, `SELECT kind FROM anticheat_bans
      WHERE ${caseFilter} AND ban_id = (SELECT id FROM player_bans WHERE uid = ?)`, ...scope, uid)
  ]);
  const ban = outcome.results[0];
  if (!ban) fail(409, 'ANTICHEAT_UNAVAILABLE', 'The player, report, or server run is no longer eligible');
  return json({ success: true, kind: ban.kind });
}
