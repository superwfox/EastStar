import { isRegistryHost, isServerId } from './registry.mjs';
import { ApiError, encoder, fail, hex, json, now, query, randomHex, readBody, sign } from './runtime.mjs';
import { completeWebLogin, endWebSession, requireWebSession, startWebLogin, webAccount, webSession } from './web-auth.mjs';
import { scheduleRegistryIssue } from './registry-notifications.mjs';
import { completedPeriodicProbe, heartbeatOnline, isServerRunOnline, liveServerState, publicServerProbe, readServerHubSnapshot, serverHubStub, serverProbeVerdict } from './server-probes.mjs';
import {
  deletePlayerReport, findModerationPlayers, listPlayerReports, readReportSnapshot, refreshReportSnapshot, setPlayerBan
} from './match-services.mjs';

const siteApi = '/api/site/';
export const serverNameMaxBytes = 63;

export function serverUploadsMatchData(server) {
  return !server.type || server.type === 'formal';
}

export async function registeredServer(db, catalog, id) {
  if (!isServerId(id)) return null;
  return catalog.get(id) ?? await query(db, `SELECT id, host, port, type, name, description, qq FROM server_applications
    WHERE id = ? AND status = 'approved'`, id).first();
}

function managedKeyConfigured(env) {
  return /^[a-f0-9]{64}$/i.test(env.EASTSTAR_SITE_SERVER_KEY ?? '');
}

export async function registeredServerKey(env, server) {
  if (!server) return null;
  if (!server.type) return JSON.parse(env.SERVER_KEYS ?? '{}')[server.id];
  if (!managedKeyConfigured(env)) return null;
  return hex(await sign(env.EASTSTAR_SITE_SERVER_KEY, `site-managed-server/v1:${server.id}`));
}

function publicApplication(row) {
  return {
    id: row.id, name: row.name, host: row.host, port: row.port, type: row.type,
    description: row.description, qq: row.qq, status: row.status, revision: row.revision, login: row.login
  };
}

function fitUtf8(value, maximum) {
  if (encoder.encode(value).byteLength <= maximum) return value;
  let bytes = 0;
  let end = 0;
  for (const character of value) {
    bytes += encoder.encode(character).byteLength;
    if (bytes > maximum) break;
    end += character.length;
  }
  return value.slice(0, end);
}

export function displayServerName(value) {
  return fitUtf8(value ?? '', serverNameMaxBytes).trim() || 'EastStar 专用服';
}

export function displayServerDescription(description, qq) {
  const group = qq ? `QQ 群：${qq}` : '';
  const room = group ? 1024 - encoder.encode(group).byteLength - 1 : 1024;
  return [fitUtf8(description ?? '', room), group].filter(Boolean).join('\n');
}

function boundedText(value, name, minimum, maximum, multiline = false) {
  if (typeof value !== 'string') fail(400, name);
  const cleaned = value.replace(/\r\n/g, '\n').trim();
  const length = Array.from(cleaned).length;
  const controls = multiline ? /[\u0000-\u0009\u000b-\u001f\u007f]/ : /[\u0000-\u001f\u007f]/;
  if (length < minimum || length > maximum || controls.test(cleaned)) fail(400, name);
  return cleaned;
}

function serverDetails(body) {
  if (!['casual', 'formal'].includes(body.type)) fail(400, 'type');
  const host = typeof body.host === 'string' ? body.host.trim().toLowerCase() : '';
  if (!isRegistryHost(host)) fail(400, 'host');
  if (!Number.isInteger(body.port) || body.port < 1 || body.port > 65535) fail(400, 'port');
  const name = boundedText(body.name, 'name', 2, serverNameMaxBytes);
  if (encoder.encode(name).byteLength > serverNameMaxBytes) fail(400, 'name');
  const description = boundedText(body.description ?? '', 'description', 0, 300, true);
  let qq = boundedText(body.qq ?? '', 'qq', 0, 160);
  if (qq && !/^[1-9]\d{4,11}$/.test(qq)) {
    const invite = URL.parse(qq);
    if (!invite || invite.origin !== 'https://qm.qq.com' || invite.username || invite.password ||
        !/^\/(?:q\/[a-z\d_-]+\/?|cgi-bin\/qm\/qr)$/i.test(invite.pathname)) fail(400, 'qq');
    qq = invite.href;
  }
  if (encoder.encode([description, qq ? `QQ 群：${qq}` : ''].filter(Boolean).join('\n')).byteLength > 1024)
    fail(400, 'description');
  return { type: body.type, host, port: body.port, name, description, qq };
}

async function siteRequestBody(request) {
  const type = request.headers.get('Content-Type')?.split(';')[0].trim().toLowerCase();
  if (type !== 'application/json') fail(415, 'unavailable');
  const body = await readBody(request, 4096);
  const value = await new Response(body).json().catch(() => null);
  if (!value || typeof value !== 'object' || Array.isArray(value)) fail(400, 'unavailable');
  return value;
}

function revisionOf(body) {
  if (!Number.isSafeInteger(body.revision) || body.revision < 1) fail(409, 'conflict');
  return body.revision;
}

async function listCertified(db, catalog, showAddress, env) {
  const timestamp = now();
  const [[applications, runs], snapshot] = await Promise.all([db.batch([
    db.prepare("SELECT id, host, port, name, description, qq, type, updated_at FROM server_applications WHERE status = 'approved'"),
    query(db, `SELECT run.server_id, run.boot_id, run.name, run.description, run.map, run.playlist, run.max_players, run.started_at, run.stopped_at, run.last_heartbeat_at,
      probe.scheduled_at AS probe_slot, COALESCE(probe.dispatched_at, probe.confirmed_at) AS probe_at,
      probe.confirmed_at AS probe_confirmed,
      (${serverProbeVerdict}) AS probe_verdict, (${heartbeatOnline}) AS heartbeat_online,
      (SELECT received.confirmed_at FROM server_status_probes AS received
        WHERE received.server_id = run.server_id AND received.boot_id = run.boot_id AND received.confirmed_at IS NOT NULL
        ORDER BY received.scheduled_at DESC LIMIT 1) AS last_reachable_at
      FROM server_runs AS run LEFT JOIN server_status_probes AS probe ON probe.challenge = (
        SELECT candidate.challenge FROM server_status_probes AS candidate
        WHERE candidate.server_id = run.server_id AND candidate.boot_id = run.boot_id
        AND ${completedPeriodicProbe('candidate')}
        ORDER BY candidate.scheduled_at DESC LIMIT 1
      ) AND run.stopped_at IS NULL`, timestamp, timestamp, timestamp, timestamp)
  ]), readServerHubSnapshot(env)]);
  const runtime = new Map(runs.results.map((run) => [run.server_id, run]));
  const published = [...catalog.values(), ...applications.results.filter((row) => !catalog.has(row.id))];
  return published.map((row) => {
    const run = runtime.get(row.id);
    const probe = publicServerProbe(run, timestamp);
    const registered = Boolean(run && run.stopped_at == null);
    const live = liveServerState(run, snapshot);
    const online = isServerRunOnline(run, live);
    const liveConnected = Boolean(live);
    return {
      id: row.id, ...(showAddress ? { host: row.host, port: row.port } : {}), status: 'approved', type: row.type ?? 'legacy',
      name: displayServerName(row.name || run?.name), description: row.type ? row.description : run?.description ?? '',
      qq: row.qq ?? '', matchData: serverUploadsMatchData(row),
      map: registered ? (live ? live.map : run.map) : undefined,
      playlist: registered ? (live ? live.playlist : run.playlist) : undefined,
      playerCount: online && live ? live.playerCount : null,
      maxPlayers: registered ? (live ? live.maxPlayers : run.max_players) : null,
      liveConnected,
      runtime: registered ? 'registered' : run ? 'stopped' : 'unregistered', lastRegisteredAt: run?.started_at,
      online,
      updatedAt: Math.max(row.updated_at ?? 0, run?.started_at ?? 0, run?.stopped_at ?? 0,
        run?.last_heartbeat_at ?? 0, probe.lastProbedAt ?? 0, live?.updatedAt ?? 0) || null,
      ...probe
    };
  }).sort((left, right) => left.name.localeCompare(right.name));
}

function legacyEndpoint(catalog, host, port) {
  return Array.from(catalog.values()).some((entry) => entry.host === host && entry.port === port);
}

async function submitServer(db, catalog, user, body) {
  const data = serverDetails(body);
  if (legacyEndpoint(catalog, data.host, data.port)) fail(409, 'conflict');
  const timestamp = now();
  const row = await query(db, `INSERT INTO server_applications
    (id, github_id, login, type, host, port, name, description, qq, status, created_at, updated_at)
    SELECT ?, ?, ?, ?, ?, ?, ?, ?, ?, 'pending', ?, ?
    WHERE NOT EXISTS (SELECT 1 FROM server_applications WHERE host = ? AND port = ? AND status = 'approved')
    ON CONFLICT DO NOTHING RETURNING *`,
  randomHex(32), user.githubId, user.login, data.type, data.host, data.port, data.name, data.description, data.qq,
  timestamp, timestamp, data.host, data.port).first();
  if (!row) fail(409, 'conflict');
  return row;
}

function stopServer(db, condition, scope, timestamp) {
  return [
    query(db, `UPDATE server_runs SET stopped_at = ? WHERE stopped_at IS NULL
      AND server_id IN (SELECT id FROM server_applications WHERE ${condition})`, timestamp, ...scope),
    query(db, `UPDATE joins SET state = 'closed', expires = ? WHERE state IN ('pending','preparing','ready','active')
      AND server_id IN (SELECT id FROM server_applications WHERE ${condition})`, timestamp, ...scope)
  ];
}

async function deactivateServer(env, ctx, id) {
  try { await serverHubStub(env)?.disconnectServer(id); }
  catch { console.warn('Unable to disconnect server', id); }
  if (typeof caches !== 'undefined') {
    const purge = caches.default.delete(new Request(new URL('/api/site/servers', env.EASTSTAR_SITE_ORIGIN))).catch(() => false);
    if (ctx?.waitUntil) ctx.waitUntil(purge);
    else await purge;
  }
  scheduleRegistryIssue(env, ctx, id);
}

async function updateApplication(env, ctx, catalog, user, id, body) {
  const db = env.DB;
  const previous = await query(db, 'SELECT * FROM server_applications WHERE id = ? AND github_id = ?', id, user.githubId).first();
  if (!previous) fail(404, 'missing');
  const revision = revisionOf(body);
  if (!['pending', 'approved'].includes(previous.status) || previous.revision !== revision) fail(409, 'conflict');
  const approved = previous.status === 'approved';
  const data = serverDetails(approved ? { host: previous.host, port: previous.port, ...body, type: previous.type } : body);
  const recheck = approved && (previous.host !== data.host || previous.port !== data.port);
  if ((!approved || recheck) && legacyEndpoint(catalog, data.host, data.port)) fail(409, 'conflict');

  const condition = `id = ? AND github_id = ? AND revision = ? AND status = ? AND NOT EXISTS (
    SELECT 1 FROM server_applications AS other WHERE other.id <> ? AND host = ? AND port = ?
    AND (status = 'approved' OR (status = 'pending' AND github_id = ?))
  )`;
  const scope = [id, user.githubId, revision, previous.status, id, data.host, data.port, user.githubId];
  const timestamp = now();
  const update = query(db, `UPDATE server_applications
    SET login = ?, type = ?, host = ?, port = ?, name = ?, description = ?, qq = ?, revision = revision + 1, updated_at = ?
    ${recheck ? ", status = 'pending', reviewed_by = NULL, reviewed_at = NULL" : ''}
    WHERE ${condition} RETURNING *`,
  user.login, data.type, data.host, data.port, data.name, data.description, data.qq, timestamp, ...scope);
  let row;
  if (recheck) {
    // Use the same guard for shutdown and edit so a conflicting save leaves the server online.
    const [, , result] = await db.batch([...stopServer(db, condition, scope, timestamp), update]);
    row = result.results[0];
    if (row) await deactivateServer(env, ctx, id);
  } else {
    row = await update.first();
  }
  if (!row) fail(409, 'conflict');
  return json({ application: publicApplication(row) });
}

async function withdrawApplication(db, user, id, body) {
  const result = await query(db, `DELETE FROM server_applications
    WHERE id = ? AND github_id = ? AND status = 'pending' AND revision = ?`, id, user.githubId, revisionOf(body)).run();
  if (!result.meta.changes) fail(409, 'conflict');
  return json({ success: true });
}

async function reviewApplication(env, catalog, user, id, body) {
  if (!['approved', 'rejected'].includes(body.status)) fail(400, 'unavailable');
  const revision = revisionOf(body);
  const row = await query(env.DB, 'SELECT host, port FROM server_applications WHERE id = ? AND revision = ?', id, revision).first();
  if (!row) fail(409, 'conflict');
  if (body.status === 'approved') {
    if (!managedKeyConfigured(env)) fail(503, 'unavailable');
    if (legacyEndpoint(catalog, row.host, row.port)) fail(409, 'conflict');
  }
  const timestamp = now();
  const result = await query(env.DB, `UPDATE server_applications
    SET status = ?, reviewed_by = ?, reviewed_at = ?, updated_at = ?, revision = revision + 1
    WHERE id = ? AND status = 'pending' AND revision = ? AND (? = 'rejected' OR NOT EXISTS (
      SELECT 1 FROM server_applications WHERE host = ? AND port = ? AND status = 'approved'
    ))`, body.status, user.githubId, timestamp, timestamp, id, revision, body.status, row.host, row.port).run();
  if (!result.meta.changes) fail(409, 'conflict');
  return json({ success: true });
}

export function createWebsite(catalog) {
  return async function handleWebsite(request, env, url, ctx) {
    const path = url.pathname.slice(siteApi.length);
    const method = request.method;
    const db = env.DB;
    try {
      if (method !== 'GET' && (url.origin !== env.EASTSTAR_SITE_ORIGIN || request.headers.get('Origin') !== url.origin)) {
        fail(403, 'forbidden');
      }
      if (path === 'session' && method === 'GET') return await webAccount(request, env, url, serverNameMaxBytes);
      if (path === 'auth/github' && method === 'GET') return await startWebLogin(env, url);
      if (path === 'auth/callback' && method === 'GET') return await completeWebLogin(request, env, url);
      if (path === 'servers' && method === 'GET') {
        const session = await webSession(request, env);
        const canViewAddresses = session?.canReview === true;
        const cache = !canViewAddresses && typeof caches !== 'undefined' ? caches.default : null;
        const cacheKey = cache ? new Request(new URL('/api/site/servers', url.origin)) : null;
        if (cacheKey) {
          const cached = await cache.match(cacheKey);
          if (cached) return cached;
        }
        const response = Response.json(
          { servers: await listCertified(db, catalog, canViewAddresses, env), canViewAddresses },
          { headers: { 'Cache-Control': canViewAddresses ? 'no-store' : 'public, max-age=15' } }
        );
        if (cacheKey) {
          const put = cache.put(cacheKey, response.clone());
          if (ctx?.waitUntil) ctx.waitUntil(put);
          else await put;
        }
        return response;
      }
      if (path === 'reports' && method === 'GET') return await readReportSnapshot(request, db, url.searchParams);
      if (path === 'logout' && method === 'POST') return await endWebSession(request, env);

      const review = path === 'review' || path.startsWith('review/');
      const user = await requireWebSession(request, env, review);
      if (path === 'applications' && method === 'GET') {
        const { results } = await query(db, `SELECT * FROM server_applications
          WHERE github_id = ? AND status <> 'withdrawn' ORDER BY created_at DESC`, user.githubId).all();
        return json({ applications: results.map(publicApplication) });
      }
      if (path === 'applications' && method === 'POST') {
        const application = await submitServer(db, catalog, user, await siteRequestBody(request));
        scheduleRegistryIssue(env, ctx, application.id);
        return json({ application: publicApplication(application) }, 201);
      }
      if (path === 'review' && method === 'GET') {
        const { results } = await db.prepare("SELECT * FROM server_applications WHERE status = 'pending' ORDER BY created_at").all();
        scheduleRegistryIssue(env, ctx);
        return json({ applications: results.map(publicApplication) });
      }
      if (path === 'review/reports' && method === 'GET') return await listPlayerReports(db, url.searchParams.get('before'));
      if (path === 'review/report-snapshot') {
        if (method === 'GET') return await readReportSnapshot(request, db, url.searchParams, true);
        if (method === 'POST') return await refreshReportSnapshot(db);
      }
      if (path === 'review/player-search' && method === 'GET') {
        return await findModerationPlayers(db, url.searchParams.get('q'));
      }
      if (path === 'review/player-ban' && method === 'POST') {
        const { uid, banned } = await siteRequestBody(request);
        const response = await setPlayerBan(db, uid, banned);
        if (banned) {
          const hub = serverHubStub(env);
          if (hub) {
            const kick = Promise.resolve(hub.broadcastKick(uid)).catch(error => {
              console.error('Failed to broadcast player kick:', error);
            });
            if (ctx?.waitUntil) ctx.waitUntil(kick);
            else await kick;
          }
        }
        return response;
      }
      const reportId = path.match(/^review\/reports\/([1-9][0-9]*)$/)?.[1];
      if (reportId && method === 'DELETE') return await deletePlayerReport(db, Number(reportId));
      const [group, id, action, extra] = path.split('/');
      if (!isServerId(id) || extra) fail(404, 'missing');
      if (group === 'review' && !action && method === 'POST') {
        const response = await reviewApplication(env, catalog, user, id, await siteRequestBody(request));
        scheduleRegistryIssue(env, ctx, id);
        return response;
      }
      if (group === 'applications' && !action && method === 'DELETE') {
        if (catalog.has(id)) fail(404, 'missing');
        const revision = revisionOf(await siteRequestBody(request));
        const owned = "id = ? AND github_id = ? AND status = 'approved' AND revision = ?";
        const scope = [id, user.githubId, revision];
        const timestamp = now();
        const [, , removed] = await db.batch([
          ...stopServer(db, owned, scope, timestamp),
          query(db, `DELETE FROM server_applications WHERE ${owned}`, ...scope)
        ]);
        if (!removed.meta.changes) fail(409, 'conflict');
        await deactivateServer(env, ctx, id);
        return json({ success: true });
      }
      if (group === 'applications' && !action && method === 'PATCH') {
        return await updateApplication(env, ctx, catalog, user, id, await siteRequestBody(request));
      }
      if (group === 'applications' && action === 'withdraw' && method === 'POST') {
        const response = await withdrawApplication(db, user, id, await siteRequestBody(request));
        scheduleRegistryIssue(env, ctx, id);
        return response;
      }
      if (group === 'applications' && action === 'key' && method === 'POST') {
        const server = await query(db, `SELECT id, port, type FROM server_applications
          WHERE id = ? AND github_id = ? AND status = 'approved'`, id, user.githubId).first();
        if (!server || catalog.has(id)) fail(404, 'missing');
        const key = await registeredServerKey(env, server);
        if (!key) fail(503, 'unavailable');
        return json({ code: `${id}:${server.port}:${key}` });
      }
      fail(404, 'missing');
    } catch (error) {
      if (error instanceof ApiError) return json({ error: error.code }, error.status);
      return json({ error: 'unavailable' }, 503);
    }
  };
}
