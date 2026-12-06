import { isPublicIPv4 } from './registry.mjs';
import { fail, hex, json, now, query, readBody, safeEqual, sign } from './runtime.mjs';

const claimWindow = 90;
const replyWindow = 24;
const batchSize = 32;
const historySeconds = 2 * 86400;
const offlineProbeCount = 3;
const heartbeatTimeout = 180;
const tokenPattern = /^[a-f0-9]{64}$/;
const challengePattern = /^[a-f0-9]{32}$/;

// A confirmation can arrive before the runner acknowledges sending the packet.
export function completedPeriodicProbe(alias) {
  return `(${alias}.confirmed_at IS NOT NULL OR (${alias}.dispatched_at IS NOT NULL AND ${alias}.expires_at <= ?))`;
}

// Alias server_runs as run and bind the current time three times.
// A fresh UDP result takes precedence. An offline UDP verdict requires a new reply to clear.
export const serverProbeVerdict = `(SELECT CASE
  WHEN COUNT(*) FILTER (WHERE confirmed_at IS NULL) = ${offlineProbeCount} THEN 0
  WHEN MAX(scheduled_at + CASE WHEN CAST(strftime('%H', scheduled_at, 'unixepoch') AS INTEGER) < 17
    THEN 300 ELSE 1800 END) + ${claimWindow + replyWindow} > ? THEN 1
END FROM (
  SELECT recent.scheduled_at, recent.confirmed_at FROM server_status_probes AS recent
  WHERE recent.server_id = run.server_id AND recent.boot_id = run.boot_id
    AND ${completedPeriodicProbe('recent')}
  ORDER BY recent.scheduled_at DESC LIMIT ${offlineProbeCount}
) AS recent_results)`;

export const heartbeatOnline = `MAX(COALESCE(run.last_heartbeat_at, 0), run.started_at) > ? - ${heartbeatTimeout}`;

// Alias server_runs as run and bind the current time twice.
// Returns 0 (UDP veto: 3 consecutive misses), 1 (fresh reachable UDP result), or NULL (no recent UDP result).
export const serverRunOnline = `run.stopped_at IS NULL AND COALESCE(${serverProbeVerdict}, ${heartbeatOnline})`;

export function serverHubStub(env) {
  return env?.SERVER_HUB ? env.SERVER_HUB.get(env.SERVER_HUB.idFromName('global')) : null;
}

export async function readServerHubSnapshot(env) {
  const hub = serverHubStub(env);
  if (!hub) return {};
  try {
    const snapshot = await hub.getSnapshot();
    return snapshot && typeof snapshot === 'object' ? snapshot : {};
  } catch {
    return {};
  }
}

export function liveServerState(run, snapshot) {
  if (!run || run.stopped_at != null) return null;
  const entry = snapshot?.[run.server_id];
  return entry && entry.bootId === run.boot_id ? entry : null;
}

export function isServerRunOnline(run, live) {
  if (!run || run.stopped_at != null) return false;
  if (run.probe_verdict !== null && run.probe_verdict !== undefined) {
    return Number(run.probe_verdict) === 1;
  }
  return Boolean(live || run.heartbeat_online);
}

export async function recordServerHeartbeat(db, server) {
  const saved = await query(db, `UPDATE server_runs SET last_heartbeat_at = ?
    WHERE server_id = ? AND boot_id = ? AND stopped_at IS NULL`, now(), server.id, server.boot).run();
  if (!saved.meta.changes) fail(403, 'UNAUTHORIZED_GAMESERVER', 'Game server run has ended');
  return new Response(null, { status: 204, headers: { 'Cache-Control': 'no-store' } });
}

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
      WHERE old.scheduled_at < ? AND (run.server_id IS NULL
        OR (old.dispatched_at IS NULL AND old.confirmed_at IS NULL) OR old.scheduled_at < (
        SELECT recent.scheduled_at FROM server_status_probes AS recent
        WHERE recent.server_id = old.server_id AND recent.boot_id = old.boot_id
          AND ${completedPeriodicProbe('recent')}
        ORDER BY recent.scheduled_at DESC LIMIT 1 OFFSET ?
      )) ORDER BY old.scheduled_at LIMIT 500
    )`, scheduledAt - historySeconds, scheduledAt, offlineProbeCount - 1)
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
      WHERE expires_at > ? AND claimed_at IS NOT NULL AND dispatched_at IS NULL
        AND challenge IN (SELECT value FROM json_each(?))`, timestamp, timestamp, JSON.stringify(challenges)).run();
    return json({ success: true });
  }

  const { results } = await query(db, `SELECT probe.challenge, run.server_id AS id, run.boot_id AS boot, run.address, run.port, app.type
    FROM server_status_probes AS probe
    JOIN server_runs AS run ON run.server_id = probe.server_id AND run.boot_id = probe.boot_id
    LEFT JOIN server_applications AS app ON app.id = run.server_id
    WHERE probe.scheduled_at = (SELECT scheduled_at FROM server_probe_schedule
      WHERE id = 1 AND scheduled_at BETWEEN ? AND ?)
      AND probe.claimed_at IS NULL AND probe.expires_at > ? AND run.stopped_at IS NULL
      AND (app.status = 'approved' OR run.server_id IN (SELECT value FROM json_each(?)))
    ORDER BY run.server_id LIMIT ?`,
  timestamp - claimWindow, timestamp, timestamp, JSON.stringify([...catalog.keys()]), batchSize).all();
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
      id: target.id, boot: target.boot };
  }));
  const candidates = jobs.filter(Boolean);
  if (!candidates.length) return json({ jobs: [] });
  const saved = await db.batch(candidates.map(job => query(db, `UPDATE server_status_probes
    SET claimed_at = ?, expires_at = ? WHERE challenge = ? AND claimed_at IS NULL AND dispatched_at IS NULL
      AND confirmed_at IS NULL AND expires_at > ? AND EXISTS (
        SELECT 1 FROM server_runs WHERE server_id = ? AND boot_id = ? AND address = ? AND port = ? AND stopped_at IS NULL
      )`, timestamp, expires, job.challenge, timestamp, job.id, job.boot, job.address, job.port)));
  return json({
    jobs: candidates.flatMap(({ id, boot, ...job }, index) => saved[index].meta.changes ? [job] : [])
  });
}

export async function confirmServerProbe(db, server, challenge) {
  if (!challengePattern.test(challenge ?? '')) fail(400, 'BAD_REQUEST', 'Invalid probe challenge');
  const timestamp = now();
  const saved = await query(db, `UPDATE server_status_probes SET confirmed_at = COALESCE(confirmed_at, ?)
    WHERE challenge = ? AND server_id = ? AND boot_id = ? AND claimed_at IS NOT NULL AND expires_at > ?`,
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
