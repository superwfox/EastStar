import { isPublicIPv4 } from './registry.mjs';
import { fail, hex, json, now, query, readBody, safeEqual, sign } from './runtime.mjs';

const claimWindow = 90;
const startupClaimWindow = 30;
const replyWindow = 24;
const batchSize = 32;
const historySeconds = 2 * 86400;
const offlineProbeCount = 3;
const tokenPattern = /^[a-f0-9]{64}$/;
const challengePattern = /^[a-f0-9]{32}$/;

// Queries using this predicate alias server_runs as run and bind the current time.
export const serverRunOnline = `run.stopped_at IS NULL AND (SELECT COUNT(*) FROM (
  SELECT recent.confirmed_at FROM server_status_probes AS recent
  WHERE recent.server_id = run.server_id AND recent.boot_id = run.boot_id
    AND (recent.confirmed_at IS NOT NULL OR recent.expires_at <= ?)
  ORDER BY recent.scheduled_at DESC LIMIT ${offlineProbeCount}
) AS recent_results WHERE recent_results.confirmed_at IS NULL) < ${offlineProbeCount}`;

export async function scheduleServerProbes(controller, env) {
  const scheduledAt = Math.floor(controller.scheduledTime / 1000);
  await env.DB.batch([
    query(env.DB, `INSERT INTO server_probe_schedule (id, scheduled_at) VALUES (1, ?)
      ON CONFLICT(id) DO UPDATE SET scheduled_at = excluded.scheduled_at
      WHERE server_probe_schedule.scheduled_at < excluded.scheduled_at`, scheduledAt),
    query(env.DB, `INSERT OR IGNORE INTO server_status_probes (challenge, server_id, boot_id, scheduled_at, expires_at)
      SELECT lower(hex(randomblob(16))), run.server_id, run.boot_id, ?, ?
      FROM server_runs AS run WHERE run.stopped_at IS NULL AND run.started_at <= ?
        AND (SELECT scheduled_at FROM server_probe_schedule WHERE id = 1) = ?`,
    scheduledAt, scheduledAt + claimWindow + replyWindow, scheduledAt, scheduledAt),
    query(env.DB, `DELETE FROM server_status_probes WHERE challenge IN (
      SELECT old.challenge FROM server_status_probes AS old
      LEFT JOIN server_runs AS run ON run.server_id = old.server_id AND run.boot_id = old.boot_id AND run.stopped_at IS NULL
      WHERE old.scheduled_at < ? AND (run.server_id IS NULL OR old.scheduled_at < (
        SELECT recent.scheduled_at FROM server_status_probes AS recent
        WHERE recent.server_id = old.server_id AND recent.boot_id = old.boot_id
          AND (recent.confirmed_at IS NOT NULL OR recent.expires_at <= ?)
        ORDER BY recent.scheduled_at DESC LIMIT 1 OFFSET ?
      )) ORDER BY old.scheduled_at LIMIT 500
    )`, scheduledAt - historySeconds, scheduledAt, offlineProbeCount - 1)
  ]);
}

export async function startupProbe(db, server, start) {
  const timestamp = now();
  if (start) {
    await query(db, `INSERT INTO server_startup_probes (server_id, boot_id, challenge, expires_at)
      SELECT server_id, boot_id, lower(hex(randomblob(16))), ? FROM server_runs
      WHERE server_id = ? AND boot_id = ? AND stopped_at IS NULL
      ON CONFLICT (server_id) DO UPDATE SET boot_id = excluded.boot_id, challenge = excluded.challenge,
        expires_at = excluded.expires_at, claimed_at = NULL, dispatched_at = NULL, confirmed_at = NULL
      WHERE server_startup_probes.boot_id <> excluded.boot_id`, timestamp + startupClaimWindow, server.id, server.boot).run();
  }
  const probe = await query(db, `SELECT expires_at, dispatched_at, confirmed_at FROM server_startup_probes
    WHERE server_id = ? AND boot_id = ?`, server.id, server.boot).first();
  if (!probe) fail(404, 'PROBE_EXPIRED', 'Startup probe is unavailable');
  if (probe.confirmed_at !== null) return json({ state: 'reachable' });
  if (probe.expires_at > timestamp) return json({ state: 'pending' });
  return json({ state: probe.dispatched_at === null ? 'unavailable' : 'no_response' });
}

const probeTables = ['server_status_probes', 'server_startup_probes'];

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
    await db.batch(probeTables.map(table => query(db, `UPDATE ${table} SET dispatched_at = ?
      WHERE expires_at > ? AND claimed_at IS NOT NULL AND dispatched_at IS NULL
        AND challenge IN (SELECT value FROM json_each(?))`, timestamp, timestamp, JSON.stringify(challenges))));
    return json({ success: true });
  }

  const { results } = await query(db, `WITH pending AS (
    SELECT 1 AS startup, challenge, server_id, boot_id FROM server_startup_probes
      WHERE claimed_at IS NULL AND expires_at > ?
    UNION ALL
    SELECT 0, challenge, server_id, boot_id FROM server_status_probes
      WHERE scheduled_at = (SELECT scheduled_at FROM server_probe_schedule
        WHERE id = 1 AND scheduled_at BETWEEN ? AND ?)
        AND claimed_at IS NULL AND expires_at > ?
    )
    SELECT probe.startup, probe.challenge, run.server_id AS id, run.boot_id AS boot, run.address, run.port, app.type
    FROM pending AS probe
    JOIN server_runs AS run ON run.server_id = probe.server_id AND run.boot_id = probe.boot_id
    LEFT JOIN server_applications AS app ON app.id = run.server_id
    WHERE run.stopped_at IS NULL
      AND (app.status = 'approved' OR run.server_id IN (SELECT value FROM json_each(?)))
    ORDER BY probe.startup DESC, run.server_id LIMIT ?`,
  timestamp, timestamp - claimWindow, timestamp, timestamp, JSON.stringify([...catalog.keys()]), batchSize).all();
  const expires = timestamp + replyWindow;
  const jobs = await Promise.all(results.map(async (target) => {
    if (!isPublicIPv4(target.address) || !Number.isInteger(target.port) || target.port < 1 || target.port > 65535) return null;
    const key = await serverKey(env, catalog.get(target.id) ?? target);
    if (!key) return null;
    const challenge = target.challenge;
    const payload = JSON.stringify({ type: 'status_probe', challenge, expires });
    const bootKey = hex(await sign(key, `boot:${target.boot}`)).slice(0, 32);
    const signature = hex(await sign(bootKey, payload));
    return { address: target.address, port: target.port, challenge, payload, signature,
      id: target.id, boot: target.boot, startup: target.startup };
  }));
  const candidates = jobs.filter(Boolean);
  if (!candidates.length) return json({ jobs: [] });
  const saved = await db.batch(candidates.map(job => query(db, `UPDATE ${probeTables[job.startup]}
    SET claimed_at = ?, expires_at = ? WHERE challenge = ? AND claimed_at IS NULL AND dispatched_at IS NULL
      AND confirmed_at IS NULL AND expires_at > ? AND EXISTS (
        SELECT 1 FROM server_runs WHERE server_id = ? AND boot_id = ? AND address = ? AND port = ? AND stopped_at IS NULL
      )`, timestamp, expires, job.challenge, timestamp, job.id, job.boot, job.address, job.port)));
  return json({
    jobs: candidates.flatMap(({ id, boot, startup, ...job }, index) => saved[index].meta.changes ? [job] : [])
  });
}

export async function confirmServerProbe(db, server, challenge) {
  if (!challengePattern.test(challenge ?? '')) fail(400, 'BAD_REQUEST', 'Invalid probe challenge');
  const timestamp = now();
  const saved = await db.batch(probeTables.map(table => query(db, `UPDATE ${table} SET confirmed_at = COALESCE(confirmed_at, ?)
    WHERE challenge = ? AND server_id = ? AND boot_id = ? AND claimed_at IS NOT NULL AND expires_at > ?`,
  timestamp, challenge, server.id, server.boot, timestamp)));
  if (!saved.some(result => result.meta.changes)) fail(404, 'PROBE_EXPIRED', 'Probe challenge is unavailable');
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
