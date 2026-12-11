import { encoder, fail, json, now, query, randomHex, readBody } from './runtime.mjs';

const reward = 200;
const maxBalance = 0x7fffffff;
const matchPattern = /^[A-Za-z0-9_-]{1,96}$/;
const mailPattern = /^[a-f0-9]{32}$/;
const activeServer = `EXISTS (SELECT 1 FROM server_runs
  WHERE server_id = ? AND boot_id = ? AND stopped_at IS NULL)`;
const serverParticipants = `(SELECT count(DISTINCT uid) FROM joins WHERE uid IN (?, ?) AND server_id = ? AND boot_id = ?
  AND (state = 'active' OR (state = 'closed' AND last_seq > 0 AND expires >= ?))) = 2`;

export const canWriteLocalSave = `NOT EXISTS (SELECT 1 FROM joins WHERE uid = ? AND (state = 'active' OR
  (state IN ('pending', 'preparing', 'ready') AND expires > ?)) AND EXISTS
  (SELECT 1 FROM server_runs WHERE server_id = joins.server_id AND boot_id = joins.boot_id AND stopped_at IS NULL))`;

async function readJson(request) {
  const body = await readBody(request, 1024);
  return await body.text().then(JSON.parse).catch(() => fail(400, 'BAD_REQUEST', 'Invalid commendation JSON'));
}

export async function submitCommendation(request, db, server, uidOf) {
  const { match_id: match, map_name: map, from_uid: from, from_name: name, to_uid: to, id: requestId } = (await readJson(request)) ?? {};
  if (typeof from !== 'string' || typeof to !== 'string' || uidOf(from) === uidOf(to) ||
      typeof match !== 'string' || !matchPattern.test(match) ||
      (requestId !== undefined && (typeof requestId !== 'string' || !mailPattern.test(requestId))) ||
      typeof map !== 'string' || !/^[A-Za-z0-9_-]{1,64}$/.test(map) ||
      typeof name !== 'string' || !name.trim() || encoder.encode(name).length > 63 ||
      /[\p{Cc}\p{Cs}\p{Zl}\p{Zp}]/u.test(name)) {
    fail(400, 'BAD_REQUEST', 'Invalid commendation');
  }

  const time = now();
  const id = requestId ?? randomHex(32);
  const [insert, duplicate, revoked] = await db.batch([
    query(db, `INSERT INTO player_commendations (id, match_id, map_name, from_uid, from_name, to_uid, credits, created_at)
      SELECT ?, ?, ?, ?, ?, ?, ?, ?
      WHERE ${activeServer} AND ${serverParticipants}
        AND NOT EXISTS (SELECT 1 FROM player_commendation_revocations WHERE id = ?)
      ON CONFLICT DO NOTHING`,
      id, match, map, from, name, to, reward, time, server.id, server.boot, from, to, server.id, server.boot, time, id),
    query(db, `SELECT id, to_uid, claimed_at FROM player_commendations WHERE match_id = ? AND from_uid = ?
      AND ${activeServer} AND ${serverParticipants}`, match, from, server.id, server.boot, from, to, server.id, server.boot, time),
    query(db, 'SELECT 1 FROM player_commendation_revocations WHERE id = ? AND match_id = ? AND from_uid = ? AND to_uid = ?',
      id, match, from, to)
  ]);
  if (insert.meta.changes) return json({ ok: true, id, can_revoke: requestId !== undefined });
  if (revoked.results.length) fail(409, 'COMMENDATION_REVOKED', 'This commendation was already withdrawn');
  if (duplicate.results.length) {
    const previous = duplicate.results[0];
    const sameTarget = previous.to_uid === to;
    return json({ success: false, error: { enum: 'ALREADY_COMMENDED', msg: 'The player already commended someone in this match' },
      same_target: sameTarget, id: sameTarget ? previous.id : null, can_revoke: sameTarget && previous.claimed_at === null }, 409);
  }
  fail(409, 'INVALID_COMMENDATION_SESSION', 'Both players must have a verified session on this game server');
}

export async function revokeCommendation(request, db, server, uidOf) {
  const { id, match_id: match, from_uid: from, to_uid: to } = (await readJson(request)) ?? {};
  if (typeof from !== 'string' || typeof to !== 'string' || uidOf(from) === uidOf(to) ||
      typeof id !== 'string' || !mailPattern.test(id) || typeof match !== 'string' || !matchPattern.test(match)) {
    fail(400, 'BAD_REQUEST', 'Invalid commendation withdrawal');
  }

  const scope = [id, match, from, to];
  const matchReceipt = 'id = ? AND match_id = ? AND from_uid = ? AND to_uid = ?';
  // In the same transaction, record the receipt and remove the unclaimed mail. A claim can only win before this batch.
  const [recorded, , existing, revoked] = await db.batch([
    query(db, `INSERT INTO player_commendation_revocations (id, match_id, from_uid, to_uid, created_at)
      SELECT id, match_id, from_uid, to_uid, created_at FROM player_commendations
      WHERE ${matchReceipt} AND claimed_at IS NULL AND ${activeServer} AND ${serverParticipants}
      ON CONFLICT (id) DO NOTHING`, ...scope, server.id, server.boot, from, to, server.id, server.boot, now()),
    query(db, `DELETE FROM player_commendations WHERE ${matchReceipt} AND changes() = 1`, ...scope),
    query(db, `SELECT claimed_at FROM player_commendations WHERE ${matchReceipt}
      AND ${activeServer} AND ${serverParticipants}`, ...scope, server.id, server.boot, from, to, server.id, server.boot, now()),
    query(db, `SELECT 1 FROM player_commendation_revocations WHERE ${matchReceipt}
      AND ${activeServer} AND ${serverParticipants}`, ...scope, server.id, server.boot, from, to, server.id, server.boot, now())
  ]);
  if (recorded.meta.changes || revoked.results.length) return json({ ok: true });
  if (existing.results[0]?.claimed_at != null) fail(409, 'ALREADY_CLAIMED', 'The recipient already claimed this reward');
  fail(404, 'COMMENDATION_NOT_FOUND', 'This commendation is unavailable on this server');
}

export async function readCommendationInbox(db, uid, before) {
  if (before !== null && !/^[a-f0-9]{32}$/.test(before)) fail(400, 'BAD_REQUEST', 'Invalid inbox cursor');
  const older = before ? `AND (created_at, id) < (
    SELECT created_at, id FROM player_commendations WHERE id = ? AND to_uid = ?
    UNION ALL
    SELECT created_at, id FROM player_commendation_revocations WHERE id = ? AND to_uid = ?
  )` : '';
  const params = before ? [uid, before, uid, before, uid] : [uid];
  const [messages, summary, save] = await db.batch([
    query(db, `SELECT id, map_name, from_name, credits, created_at, claimed_at IS NOT NULL AS claimed
      FROM player_commendations WHERE to_uid = ? ${older} ORDER BY created_at DESC, id DESC LIMIT 31`, ...params),
    query(db, 'SELECT count(*) AS n FROM player_commendations WHERE to_uid = ? AND claimed_at IS NULL', uid),
    query(db, 'SELECT commendation_credits FROM saves WHERE uid = ?', uid)
  ]);
  return json({
    messages: messages.results.slice(0, 30).map(message => ({ ...message, claimed: Boolean(message.claimed) })),
    before: before ?? '',
    next_before: messages.results.length > 30 ? messages.results[29].id : '',
    unclaimed_count: summary.results[0].n,
    commendation_credits: save.results[0]?.commendation_credits ?? 0
  });
}

function awardCredits(data) {
  const bytes = new Uint8Array(data).slice();
  const view = new DataView(bytes.buffer);
  // Version 231 starts with five int32 fields, followed by two arrays of 20 int32s.
  if (view.byteLength < 184 || view.getUint32(0, true) !== 231) {
    fail(409, 'INCOMPATIBLE_PERSISTENCE', 'This persistence format cannot receive this reward');
  }
  for (const offset of [16, 180]) {
    const balance = view.getInt32(offset, true);
    if (balance < 0 || balance > maxBalance - reward) fail(409, 'INCOMPATIBLE_PERSISTENCE', 'The balance cannot receive this reward');
    view.setInt32(offset, balance + reward, true);
  }
  return bytes.buffer;
}

export async function claimCommendation(request, db, uid, starter) {
  const { mail_id: id } = (await readJson(request)) ?? {};
  if (typeof id !== 'string' || !/^[a-f0-9]{32}$/.test(id)) fail(400, 'BAD_REQUEST', 'Invalid mail ID');

  // Rebase on concurrent lobby saves. The save write runs only if the claim immediately before it changed one row.
  for (let attempt = 0; attempt < 3; attempt++) {
    const time = now();
    const [availability, mail, saved] = await db.batch([
      query(db, `SELECT ${canWriteLocalSave} AS ready`, uid, time),
      query(db, 'SELECT claimed_at FROM player_commendations WHERE id = ? AND to_uid = ?', id, uid),
      query(db, 'SELECT data, commendation_credits FROM saves WHERE uid = ?', uid)
    ]);
    if (!availability.results[0].ready) fail(409, 'SAVE_PENDING', 'Finish leaving the game server before claiming this reward');
    if (!mail.results.length) {
      if (await query(db, 'SELECT 1 FROM player_commendation_revocations WHERE id = ? AND to_uid = ?', id, uid).first()) {
        fail(409, 'COMMENDATION_REVOKED', 'The commendation was withdrawn');
      }
      fail(409, 'ALREADY_CLAIMED', 'The reward was already claimed or is unavailable');
    }
    if (mail.results[0].claimed_at !== null) fail(409, 'ALREADY_CLAIMED', 'The reward was already claimed');
    const snapshot = saved.results[0];
    const previous = snapshot?.commendation_credits ?? 0;
    if (previous > maxBalance - reward) fail(409, 'INCOMPATIBLE_PERSISTENCE', 'Too many rewards to apply this claim');
    const data = awardCredits(snapshot?.data ?? starter);
    const total = previous + reward;
    const [claim] = await db.batch([
      query(db, `UPDATE player_commendations SET claimed_at = ?
        WHERE id = ? AND to_uid = ? AND claimed_at IS NULL AND ${canWriteLocalSave}
          AND (SELECT data FROM saves WHERE uid = ?) IS ?
          AND COALESCE((SELECT commendation_credits FROM saves WHERE uid = ?), 0) = ?`,
        time, id, uid, uid, time, uid, snapshot ? new Uint8Array(snapshot.data).slice().buffer : null, uid, previous),
      query(db, `INSERT INTO saves (uid, data, saved_at, commendation_credits) SELECT ?, ?, ?, ? WHERE changes() = 1
        ON CONFLICT (uid) DO UPDATE SET data = excluded.data, saved_at = excluded.saved_at,
          commendation_credits = excluded.commendation_credits`, uid, data, time, total)
    ]);
    if (claim.meta.changes) return json({ ok: true, credits: reward, commendation_credits: total });
  }
  fail(409, 'SAVE_PENDING', 'The save changed while applying the reward. Try again.');
}
