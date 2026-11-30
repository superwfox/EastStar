import { isPublicIPv4 } from './registry.mjs';
import { fail, hex, json, now, query, randomHex, readBody, safeEqual, sign } from './runtime.mjs';

const claimWindow = 90;
const replyWindow = 24;
const batchSize = 32;
const historySeconds = 2 * 86400;
const tokenPattern = /^[a-f0-9]{64}$/;
const challengePattern = /^[a-f0-9]{32}$/;

export async function scheduleServerProbes(controller, env) {
  if (!tokenPattern.test(env.EASTSTAR_PROBE_TOKEN ?? '')) return;
  const scheduledAt = Math.floor(controller.scheduledTime / 1000);
  await env.DB.batch([
    query(env.DB, `INSERT INTO server_probe_schedule (id, scheduled_at) VALUES (1, ?)
      ON CONFLICT(id) DO UPDATE SET scheduled_at = excluded.scheduled_at
      WHERE server_probe_schedule.scheduled_at < excluded.scheduled_at`, scheduledAt),
    query(env.DB, `DELETE FROM server_status_probes WHERE challenge IN (
      SELECT challenge FROM server_status_probes WHERE scheduled_at < ? ORDER BY scheduled_at LIMIT 500
    )`, scheduledAt - historySeconds)
  ]);
}

export async function handleProbeRunner(request, env, path, catalog, serverKey) {
  const token = env.EASTSTAR_PROBE_TOKEN;
  if (!tokenPattern.test(token ?? '') || !safeEqual(request.headers.get('Authorization'), `Bearer ${token}`)) {
    fail(403, 'PROBE_FORBIDDEN', 'Probe runner is not authorized');
  }
  const db = env.DB;
  const timestamp = now();
  if (path === '/server/status-probe/sent') {
    let challenges;
    try {
      challenges = JSON.parse(await (await readBody(request, 2048)).text()).challenges;
    } catch (error) {
      if (!(error instanceof SyntaxError || error instanceof TypeError)) throw error;
      fail(400, 'BAD_REQUEST', 'Invalid probe acknowledgment');
    }
    if (!Array.isArray(challenges) || challenges.length > batchSize ||
        challenges.some(value => typeof value !== 'string' || !challengePattern.test(value))) {
      fail(400, 'BAD_REQUEST', 'Invalid probe acknowledgment');
    }
    await query(db, `UPDATE server_status_probes SET dispatched_at = ?
      WHERE expires_at > ? AND dispatched_at IS NULL AND challenge IN (SELECT value FROM json_each(?))`,
    timestamp, timestamp, JSON.stringify(challenges)).run();
    return json({ success: true });
  }

  const schedule = await query(db, `SELECT scheduled_at FROM server_probe_schedule
    WHERE id = 1 AND scheduled_at BETWEEN ? AND ?`, timestamp - claimWindow, timestamp).first();
  if (!schedule) return json({ jobs: [] });
  const { scheduled_at } = schedule;
  const { results } = await query(db, `SELECT run.server_id AS id, run.boot_id AS boot, run.address, run.port, app.type
    FROM server_runs AS run LEFT JOIN server_applications AS app ON app.id = run.server_id
    WHERE run.stopped_at IS NULL AND (app.status = 'approved' OR run.server_id IN (SELECT value FROM json_each(?)))
    AND NOT EXISTS (SELECT 1 FROM server_status_probes WHERE server_id = run.server_id AND scheduled_at = ?)
    ORDER BY run.server_id LIMIT ?`, JSON.stringify([...catalog.keys()]), scheduled_at, batchSize).all();
  const expires = timestamp + replyWindow;
  const jobs = await Promise.all(results.map(async (target) => {
    if (!isPublicIPv4(target.address) || !Number.isInteger(target.port) || target.port < 1 || target.port > 65535) return null;
    const key = await serverKey(env, catalog.get(target.id) ?? target);
    if (!key) return null;
    const challenge = randomHex(32);
    const payload = JSON.stringify({ type: 'status_probe', challenge, expires });
    const bootKey = hex(await sign(key, `boot:${target.boot}`)).slice(0, 32);
    const signature = hex(await sign(bootKey, payload));
    return { address: target.address, port: target.port, challenge, payload, signature, id: target.id, boot: target.boot };
  }));
  const candidates = jobs.filter(Boolean);
  if (!candidates.length) return json({ jobs: [] });
  const saved = await db.batch(candidates.map(job => query(db, `INSERT OR IGNORE INTO server_status_probes
    (challenge, server_id, boot_id, scheduled_at, expires_at)
    SELECT ?, server_id, boot_id, ?, ? FROM server_runs
    WHERE server_id = ? AND boot_id = ? AND address = ? AND port = ? AND stopped_at IS NULL`,
  job.challenge, scheduled_at, expires, job.id, job.boot, job.address, job.port)));
  return json({
    jobs: candidates.flatMap(({ id, boot, ...job }, index) => saved[index].meta.changes ? [job] : [])
  });
}

export async function confirmServerProbe(db, server, challenge) {
  if (!challengePattern.test(challenge ?? '')) fail(400, 'BAD_REQUEST', 'Invalid probe challenge');
  const timestamp = now();
  const saved = await query(db, `UPDATE server_status_probes SET confirmed_at = COALESCE(confirmed_at, ?)
    WHERE challenge = ? AND server_id = ? AND boot_id = ? AND expires_at > ?`,
  timestamp, challenge, server.id, server.boot, timestamp).run();
  if (!saved.meta.changes) fail(404, 'PROBE_EXPIRED', 'Probe challenge is unavailable');
  return json({ success: true });
}

export function publicServerProbe(run, timestamp) {
  const checkedAt = run?.probe_at ?? null;
  const lastReachableAt = run?.last_reachable_at ?? null;
  if (checkedAt === null) return { reachability: 'unknown', lastProbedAt: null, lastReachableAt };
  const interval = new Date(run.probe_slot * 1000).getUTCHours() < 17 ? 300 : 1800;
  const stale = timestamp >= run.probe_slot + interval + claimWindow + replyWindow;
  return {
    reachability: stale ? 'stale' : run.probe_confirmed ? 'reachable' : 'no_response',
    lastProbedAt: checkedAt,
    lastReachableAt
  };
}
