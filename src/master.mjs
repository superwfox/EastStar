import { resolve4 } from 'node:dns/promises';
import { isPublicIPv4 } from './registry.mjs';
import { ApiError, encoder, fail, hash, hex, json, noStore, now, query, randomHex, readBody, safeEqual, sign } from './runtime.mjs';
import {
  createWebsite, displayServerDescription, displayServerName, registeredServer, registeredServerKey, serverNameMaxBytes, serverUploadsMatchData
} from './website.mjs';
import { authorizeTtdmUpload, banReason, submitPlayerReport } from './match-services.mjs';
import { canWriteLocalSave, claimCommendation, readCommendationInbox, revokeCommendation, submitCommendation } from './commendations.mjs';
import { enforceAimDetection } from './anticheat.mjs';
import { confirmServerProbe, handleProbeRunner, heartbeatOnline, isServerRunOnline, liveServerState, readServerHubSnapshot, recordServerHeartbeat, serverHubStub, serverProbeVerdict } from './server-probes.mjs';

const persistenceLimit = 0xddcd;
const ticketPattern = /^[a-f0-9]{31}$/;

function uidOf(value) {
  if (!/^[1-9][0-9]{0,19}$/.test(value ?? '') || BigInt(value) > 18446744073709551615n) {
    fail(400, 'BAD_REQUEST', 'Invalid EA account ID');
  }
  return value;
}

async function requireUnbannedPlayer(db, uid) {
  if (await query(db, 'SELECT 1 FROM player_bans WHERE uid = ?', uid).first()) {
    fail(403, 'CONNECTION_REJECTED', banReason);
  }
}

function field(value, maximum) {
  if (typeof value !== 'string' || encoder.encode(value).byteLength > maximum || /[\u0000-\u001f\u007f]/.test(value)) {
    fail(400, 'BAD_REQUEST', 'Invalid server metadata');
  }
  return value;
}

async function readForm(request, limit) {
  const body = await readBody(request, limit);
  const contentType = request.headers.get('Content-Type');
  const headers = contentType ? { 'Content-Type': contentType } : undefined;
  // Multipart boundaries are case-sensitive. Blob.type would lowercase them.
  try {
    return await new Response(body, { headers }).formData();
  } catch {
    fail(400, 'BAD_REQUEST', 'Invalid form data');
  }
}

function eaLoginUnavailable(ray, phase, upstreamStatus = null) {
  console.warn(JSON.stringify({ event: 'ea_origin_auth_unavailable', ray, phase, upstreamStatus }));
  fail(503, 'INTERNAL_SERVER_ERROR', 'EA login is temporarily unavailable');
}

async function verifyEA(uid, token, ray) {
  if (!token || token.length > 2048) fail(401, 'UNAUTHORIZED', 'EA login required');
  const url = new URL('https://r2-pc.stryder.respawn.com/nucleus-oauth.php');
  url.search = new URLSearchParams({ qt: 'origin-requesttoken', type: 'server_token', code: token,
    forceTrial: '0', proto: '0', json: '1', env: 'production', userId: BigInt(uid).toString(16).toUpperCase() });
  let response;
  try {
    response = await fetch(url, { cache: 'no-store', redirect: 'manual', signal: AbortSignal.timeout(5000) });
  } catch (error) {
    eaLoginUnavailable(ray, error?.name === 'TimeoutError' ? 'fetch_timeout' : 'fetch_failed');
  }
  if (response.status >= 300 && response.status < 400) {
    eaLoginUnavailable(ray, 'upstream_redirect', response.status);
  }

  let body;
  try {
    body = await response.text();
  } catch (error) {
    eaLoginUnavailable(ray, error?.name === 'TimeoutError' ? 'body_timeout' : 'body_read_failed', response.status);
  }
  if (!body.trim()) eaLoginUnavailable(ray, 'empty_response', response.status);

  let identity;
  try {
    identity = JSON.parse(body);
  } catch {
    try {
      identity = JSON.parse(body.replaceAll('"{', '{').replaceAll('}"', '}'));
    } catch {
      eaLoginUnavailable(ray, 'invalid_json', response.status);
    }
  }
  if (!response.ok && identity?.success !== false) eaLoginUnavailable(ray, 'upstream_http_error', response.status);

  if (identity?.success === false) fail(401, 'UNAUTHORIZED', 'EA rejected this login');
  if (!identity?.storeUri?.includes('/titanfall-2')) fail(403, 'UNAUTHORIZED_GAME', 'Titanfall 2 ownership could not be confirmed');
  if (Number(identity.hasOnlineAccess) !== 1) fail(403, 'UNAUTHORIZED_MULTIPLAYER', 'EA multiplayer is unavailable for this account');
  return typeof identity.userName === 'string' ? field(identity.userName, 63) : '';
}

export function createMaster(registry, starterData) {
  const catalog = new Map(registry.map(server => [server.id, server]));
  const website = createWebsite(catalog);
  const starter = Uint8Array.from(atob(starterData), byte => byte.charCodeAt(0));

  async function clientAuth(db, uid, token) {
    if (!/^[a-f0-9]{32}$/.test(token ?? '')) fail(401, 'INVALID_MASTERSERVER_TOKEN', 'Sign in to EastStar again');
    const player = await query(db, `SELECT players.uid, username, COALESCE(player_titles.title, '') AS title
      FROM players LEFT JOIN player_titles ON player_titles.uid = players.uid
      WHERE players.uid = ? AND token_hash = ? AND token_expires > ?`,
      uid, await hash(token), now()).first();
    if (!player) fail(401, 'INVALID_MASTERSERVER_TOKEN', 'Sign in to EastStar again');
    return player;
  }

  async function serverAuth(request, env, db, requireBoot = true) {
    const id = request.headers.get('X-EastStar-Server');
    const boot = request.headers.get('X-EastStar-Boot');
    const bearer = request.headers.get('Authorization')?.match(/^Bearer ([a-f0-9]{64})$/)?.[1];
    if (!bearer || (requireBoot && !/^[a-f0-9]{32}$/.test(boot ?? ''))) {
      fail(403, 'UNAUTHORIZED_GAMESERVER', 'Game server is not authorized');
    }
    const entry = await registeredServer(db, catalog, id);
    const key = await registeredServerKey(env, entry);
    if (!safeEqual(bearer, key)) fail(403, 'UNAUTHORIZED_GAMESERVER', 'Game server is not authorized');
    return { id, boot, key, entry };
  }

  async function passwordHash(server, value) {
    const password = field(value, 128);
    return password ? await hash(`${server.key}:${password}`) : '';
  }

  async function register(request, db, server, params) {
    const { entry } = server;
    const addresses = isPublicIPv4(entry.host) ? [entry.host] : await resolve4(entry.host);
    if (!addresses.length || addresses.some(address => !isPublicIPv4(address))) {
      fail(400, 'BAD_REQUEST', 'The registered hostname must resolve to public IPv4');
    }
    if (Number(params.get('port')) !== entry.port) fail(400, 'BAD_REQUEST', 'Game port does not match the approved registry entry');
    const form = await readForm(request, 65536);
    const modInfo = form.get('modinfo');
    const parsed = modInfo instanceof File ? JSON.parse(await modInfo.text()) : { Mods: [] };
    if (!Array.isArray(parsed.Mods) || parsed.Mods.length > 128) fail(400, 'BAD_REQUEST', 'Invalid server mod list');
    const mods = JSON.stringify({ Mods: parsed.Mods.map(mod => ({ Name: field(mod.Name, 127), Version: field(mod.Version, 63),
      RequiredOnClient: mod.RequiredOnClient === true })) });
    const maximum = Number(params.get('maxPlayers'));
    if (!Number.isInteger(maximum) || maximum < 1 || maximum > 255) fail(400, 'BAD_REQUEST', 'Invalid player limit');

    const name = entry.type ? displayServerName(entry.name) : field(params.get('name') ?? '', serverNameMaxBytes);
    const description = entry.type ? displayServerDescription(entry.description) : field(params.get('description') ?? '', 1024);
    const values = [addresses[0], entry.port, name, description,
      field(params.get('map') ?? '', 31), field(params.get('playlist') ?? '', 31), maximum,
      await passwordHash(server, params.get('password') ?? ''), mods, now()];
    const [, result] = await db.batch([
      query(db, 'INSERT OR IGNORE INTO server_boots (server_id, boot_id) VALUES (?, ?)', server.id, server.boot),
      query(db, `INSERT INTO server_runs (server_id, boot_id, generation, address, port, name, description, map, playlist, max_players,
               password_hash, mods, started_at)
        SELECT ?, ?, generation, ?, ?, ?, ?, ?, ?, ?, ?, ?, ? FROM server_boots WHERE server_id = ? AND boot_id = ?
          ${entry.type ? "AND EXISTS (SELECT 1 FROM server_applications WHERE id = server_boots.server_id AND status = 'approved')" : ''}
        ON CONFLICT (server_id) DO UPDATE SET boot_id = excluded.boot_id, generation = excluded.generation,
          address = excluded.address, port = excluded.port, name = excluded.name, description = excluded.description, map = excluded.map,
          playlist = excluded.playlist, max_players = excluded.max_players, password_hash = excluded.password_hash, mods = excluded.mods,
          started_at = excluded.started_at, stopped_at = NULL,
          last_heartbeat_at = CASE WHEN server_runs.boot_id = excluded.boot_id THEN server_runs.last_heartbeat_at END
        WHERE excluded.generation > server_runs.generation OR
          (excluded.generation = server_runs.generation AND server_runs.stopped_at IS NULL)`,
      server.id, server.boot, ...values, server.id, server.boot)
    ]);
    if (!result.meta.changes) fail(409, 'UNAUTHORIZED_GAMESERVER', 'This server run is no longer current');
    const signatureKey = hex(await sign(server.key, `boot:${server.boot}`)).slice(0, 32);
    return json({ success: true, id: server.id, serverAuthToken: signatureKey });
  }

  async function beginJoin(db, env, params) {
    const uid = uidOf(params.get('id'));
    const player = await clientAuth(db, uid, params.get('playerToken'));
    await requireUnbannedPlayer(db, uid);
    const id = params.get('server');
    const entry = await registeredServer(db, catalog, id);
    const timestamp = now();
    const row = entry && await query(db, `SELECT run.*, (${serverProbeVerdict}) AS probe_verdict, (${heartbeatOnline}) AS heartbeat_online FROM server_runs AS run
      WHERE run.server_id = ? AND run.stopped_at IS NULL`, timestamp, timestamp, timestamp, id).first();
    let live = null;
    if (row && (row.probe_verdict === null || row.probe_verdict === undefined) && !row.heartbeat_online) {
      live = liveServerState(row, await readServerHubSnapshot(env));
    }
    const server = isServerRunOnline(row, live) ? row : null;
    const secret = await registeredServerKey(env, entry);
    if (!server || !secret) fail(404, 'GAMESERVER_NOT_FOUND', 'The game server is unavailable');
    if (server.password_hash && !safeEqual(server.password_hash, await hash(`${secret}:${field(params.get('password') ?? '', 128)}`))) {
      fail(403, 'UNAUTHORIZED_PWD', 'Incorrect server password');
    }
    if (params.get('stage') === 'check') return json({ success: true, ip: server.address, port: server.port, authToken: '' });
    const [previous] = (await query(db, `SELECT server_id FROM joins WHERE uid = ? AND state IN ('pending', 'preparing', 'ready', 'active')`, uid).all()).results;
    const previousRetired = previous && !await registeredServer(db, catalog, previous.server_id);
    const time = now();
    const ticket = randomHex(31);
    const expires = time + 30;
    const [, result] = await db.batch([
      query(db, `UPDATE joins SET state = 'closed', expires = ? WHERE uid = ? AND state IN ('pending', 'preparing', 'ready', 'active')
        AND NOT EXISTS (SELECT 1 FROM player_bans WHERE uid = joins.uid)
        AND (state = 'pending' OR (state <> 'active' AND expires <= ?) OR server_id = ? OR NOT EXISTS
        (SELECT 1 FROM server_runs WHERE server_id = joins.server_id AND boot_id = joins.boot_id AND stopped_at IS NULL))`,
      time + 600, uid, time, previousRetired ? previous.server_id : ''),
      query(db, `INSERT OR IGNORE INTO joins (ticket, uid, server_id, boot_id, state, expires)
        SELECT ?, ?, server_id, boot_id, 'pending', ? FROM server_runs WHERE server_id = ? AND boot_id = ? AND stopped_at IS NULL
        AND NOT EXISTS (SELECT 1 FROM player_bans WHERE uid = ?)`,
      ticket, uid, expires, id, server.boot_id, uid),
      query(db, `DELETE FROM joins WHERE ticket IN
        (SELECT ticket FROM joins WHERE expires BETWEEN 1 AND ? AND state IN ('pending', 'preparing', 'ready', 'closed', 'rejected') LIMIT 32)`, time - 600)
    ]);
    if (!result.meta.changes) {
      await requireUnbannedPlayer(db, uid);
      fail(409, 'SAVE_PENDING', 'The previous server has not confirmed your final save. Try again after leaving it.');
    }
    const payload = `{"type":"connect","token":${JSON.stringify(ticket)},"uid":${uid},"username":${JSON.stringify(player.username)},"title":${JSON.stringify(player.title)},"time":${time},"expires":${expires}}`;
    const signatureKey = hex(await sign(secret, `boot:${server.boot_id}`)).slice(0, 32);
    return json({ success: true, ip: server.address, port: server.port, authToken: ticket, expires,
      prepare: { payload, signature: hex(await sign(signatureKey, payload)) } });
  }

  function bearerToken(request) {
    return request.headers.get('Authorization')?.match(/^Bearer ([a-f0-9]{32})$/)?.[1];
  }

  async function readPersistence(request) {
    const form = await readForm(request, persistenceLimit + 4096);
    const part = form.get('pdata');
    if (!(part instanceof File) || part.size < starter.byteLength || part.size > persistenceLimit) {
      fail(400, 'BAD_REQUEST', 'Invalid persistence file');
    }
    return await part.arrayBuffer();
  }

  async function save(request, db, params, server) {
    const uid = uidOf(params.get('id'));
    const ticket = params.get('session');
    const sequence = Number(params.get('seq'));
    const final = params.get('final');
    if (!ticketPattern.test(ticket ?? '') || !Number.isSafeInteger(sequence) || sequence < 1 || !['0', '1'].includes(final)) {
      fail(400, 'BAD_REQUEST', 'Invalid save session');
    }
    const data = await readPersistence(request);
    const digest = `${final}:${await hash(data)}`;
    const time = now();
    const scope = [ticket, uid, server.id, server.boot];
    const guard = `ticket = ? AND uid = ? AND server_id = ? AND boot_id = ? AND last_seq < ? AND
      (state = 'active' OR (state = 'ready' AND expires > ?)) AND EXISTS
      (SELECT 1 FROM server_runs WHERE server_id = joins.server_id AND boot_id = joins.boot_id AND stopped_at IS NULL)`;
    const saveProgress = serverUploadsMatchData(server.entry) ? [query(db,
      `INSERT INTO saves (uid, data, saved_at) SELECT uid, ?, ? FROM joins WHERE ${guard}
       ON CONFLICT (uid) DO UPDATE SET data = excluded.data, saved_at = excluded.saved_at`, data, time, ...scope, sequence, time)] : [];
    // Casual servers still acknowledge save sequence and final disconnect so the join can close.
    const [update, receipt] = (await db.batch([
      ...saveProgress,
      query(db, `UPDATE joins SET last_seq = ?, last_hash = ?, state = ?, expires = ? WHERE ${guard}`,
        sequence, digest, final === '1' ? 'closed' : 'active', final === '1' ? time + 600 : 0, ...scope, sequence, time),
      query(db, 'SELECT last_seq, last_hash FROM joins WHERE ticket = ? AND uid = ? AND server_id = ? AND boot_id = ?', ...scope)
    ])).slice(-2);
    if (update.meta.changes || (receipt.results[0]?.last_seq === sequence && receipt.results[0]?.last_hash === digest)) return json({ success: true });
    fail(409, 'UNAUTHORIZED_GAMESERVER', 'Save session has ended or a newer save is already stored');
  }

  async function saveLocal(request, db, params) {
    const uid = uidOf(params.get('id'));
    await clientAuth(db, uid, bearerToken(request));
    const data = await readPersistence(request);
    const time = now();
    const credits = params.get('commendationCredits') ?? '0';
    if (!/^\d{1,10}$/.test(credits) || Number(credits) > 0x7fffffff) fail(400, 'BAD_REQUEST', 'Invalid reward revision');
    const [availability, result] = await db.batch([
      query(db, `SELECT ${canWriteLocalSave} AS ready`, uid, time),
      query(db, `INSERT INTO saves (uid, data, saved_at) SELECT ?, ?, ? WHERE ${canWriteLocalSave}
        AND COALESCE((SELECT commendation_credits FROM saves WHERE uid = ?), 0) = ?
        ON CONFLICT (uid) DO UPDATE SET data = excluded.data, saved_at = excluded.saved_at`,
        uid, data, time, uid, time, uid, Number(credits))
    ]);
    if (!availability.results[0].ready) fail(409, 'SAVE_PENDING', 'Finish leaving the game server before saving local lobby progress');
    if (!result.meta.changes) fail(409, 'STALE_COMMENDATION_BALANCE', 'Reload the latest commendation rewards before saving');
    return json({ success: true });
  }

  return async function handle(request, env, ctx) {
    const url = new URL(request.url);
    const path = url.pathname;
    const params = url.searchParams;
    const siteRequest = path.startsWith('/api/site/');
    if (!siteRequest && !/^\/(?:client|server|accounts)\//.test(path)) return env.ASSETS.fetch(request);
    if (env.PUBLIC_HOST && url.hostname !== env.PUBLIC_HOST) return json({ success: false }, 404);
    if (siteRequest) return website(request, env, url, ctx);
    const db = env.DB;
    try {
      if (path === '/client/servers' && request.method === 'GET') {
        const cache = typeof caches !== 'undefined' ? caches.default : null;
        const cacheKey = cache ? new Request(new URL('/client/servers', url.origin)) : null;
        if (cacheKey) {
          const cached = await cache.match(cacheKey);
          if (cached) return cached;
        }
        const timestamp = now();
        const [dbResult, snapshot] = await Promise.all([query(db, `SELECT run.*, application.status AS application_status, application.name AS approved_name, application.description AS approved_description, application.qq AS approved_qq, (${serverProbeVerdict}) AS probe_verdict, (${heartbeatOnline}) AS heartbeat_online FROM server_runs AS run LEFT JOIN server_applications AS application ON application.id = run.server_id WHERE run.stopped_at IS NULL ORDER BY COALESCE(application.name, run.name)`, timestamp, timestamp, timestamp).all(), readServerHubSnapshot(env)]);
        const list = dbResult.results.filter(server => (catalog.has(server.server_id) || server.application_status === 'approved') && isServerRunOnline(server, liveServerState(server, snapshot))).map(server => {

          const managed = !catalog.has(server.server_id);
          const live = liveServerState(server, snapshot);





          return {
            id: server.server_id, name: displayServerName(managed ? server.approved_name : server.name),
            description: displayServerDescription(managed ? server.approved_description : server.description,
              managed ? server.approved_qq : ''), map: live ? live.map : server.map, playlist: live ? live.playlist : server.playlist,
            region: '', playerCount: live ? live.playerCount : 0, maxPlayers: live ? live.maxPlayers : server.max_players, hasPassword: Boolean(server.password_hash),
            modInfo: JSON.parse(server.mods), lastRegisteredAt: server.started_at
          };
        });
        const response = Response.json(list, { headers: { 'Cache-Control': 'public, max-age=15' } });
        if (cacheKey) {
          const put = cache.put(cacheKey, response.clone());
          if (ctx?.waitUntil) ctx.waitUntil(put);
          else await put;
        }
        return response;
      }
      if (path === '/client/mainmenupromos' && request.method === 'GET') return json({});
      if (path === '/client/announcements' && request.method === 'GET') return json({});
      if (path === '/client/origin_auth' && request.method === 'GET') {
        const uid = uidOf(params.get('id'));
        const header = request.headers.get('CF-Ray');
        const ray = /^[a-f0-9]{16,32}(?:-[A-Z0-9]{3,5})?$/i.test(header ?? '') ? header : null;
        const username = await verifyEA(uid, params.get('token'), ray);
        const token = randomHex(32);
        await query(db, `INSERT INTO players (uid, username, token_hash, token_expires) VALUES (?, ?, ?, ?) ON CONFLICT (uid) DO UPDATE SET username = excluded.username,
          token_hash = excluded.token_hash, token_expires = excluded.token_expires`, uid, username, await hash(token), now() + 86400).run();
        return json({ success: true, token });
      }
      if (path === '/client/auth_with_self' && request.method === 'POST') {
        const uid = uidOf(params.get('id'));
        const player = await clientAuth(db, uid, params.get('playerToken'));
        const row = await query(db, 'SELECT data, commendation_credits FROM saves WHERE uid = ?', uid).first();
        return json({ success: true, id: uid, authToken: randomHex(31), title: player.title,
          commendationCredits: row?.commendation_credits ?? 0, persistentData: Array.from(row?.data ?? starter) });
      }
      if (path === '/client/title' && ['GET', 'POST'].includes(request.method)) {
        const uid = uidOf(params.get('id'));
        const token = bearerToken(request);
        const player = await clientAuth(db, uid, token);
        if (request.method === 'GET') return json({ title: player.title });
        const body = await new Response(await readBody(request, 1024)).json().catch(() => null);
        const title = typeof body?.title === 'string' ? body.title.trim() : null;
        if (title === null || encoder.encode(title).byteLength > 15 || /[\p{Cc}\p{Cs}\p{Zl}\p{Zp}]/u.test(title)) {
          fail(400, 'BAD_REQUEST', 'Title must fit in 15 UTF-8 bytes and contain no control characters');
        }
        const updated = await query(db, `INSERT INTO player_titles (uid, title)
          SELECT uid, ? FROM players WHERE uid = ? AND token_hash = ? AND token_expires > ?
          ON CONFLICT (uid) DO UPDATE SET title = excluded.title`,
          title, uid, await hash(token), now()).run();
        if (!updated.meta.changes) fail(401, 'INVALID_MASTERSERVER_TOKEN', 'Sign in to EastStar again');
        return json({ title });
      }
      if (path === '/client/auth_with_server' && request.method === 'POST') return await beginJoin(db, env, params);
      if (path === '/client/join_status' && request.method === 'POST') {
        const uid = uidOf(params.get('id'));
        await clientAuth(db, uid, bearerToken(request));
        const join = await query(db, 'SELECT state, expires, reject_reason FROM joins WHERE ticket = ? AND uid = ?', params.get('ticket'), uid).first();
        if (!join || (join.state !== 'active' && join.expires <= now())) fail(404, 'CONNECTION_REJECTED', 'Join ticket expired');
        return json({ success: true, state: join.state, reason: join.reject_reason });
      }
      if (path === '/client/friends_status' && request.method === 'POST') {
        await clientAuth(db, uidOf(params.get('id')), bearerToken(request));
        const body = await new Response(await readBody(request, 8192)).json().catch(() => null);
        if (!Array.isArray(body?.uids) || body.uids.length > 200 || body.uids.some(id => typeof id !== 'string'))
          fail(400, 'BAD_REQUEST', 'Expected up to 200 EA IDs');
        const ids = [...new Set(body.uids.map(uidOf))];
        const friends = {};
        if (!ids.length) return json({ friends });
        const time = now();
        // One JSON parameter keeps 200 IDs below the D1 bind limit.
        const [rows, snapshot] = await Promise.all([query(db, `SELECT j.uid, run.server_id, run.boot_id,
          run.name, run.map, run.playlist, run.max_players, COALESCE(run.password_hash,'') != '' AS locked,
          app.name AS approved_name, app.status, (${serverProbeVerdict}) AS probe_verdict, (${heartbeatOnline}) AS heartbeat_online
          FROM joins j JOIN server_runs run ON run.server_id=j.server_id AND run.boot_id=j.boot_id
          LEFT JOIN server_applications app ON app.id=run.server_id
          WHERE j.uid IN (SELECT value FROM json_each(?)) AND j.state IN ('ready','active')
          AND (j.state='active' OR j.expires>?) AND run.stopped_at IS NULL`,
        time, time, time, JSON.stringify(ids), time).all(), readServerHubSnapshot(env)]);
        for (const row of rows.results) {
          const live = liveServerState(row, snapshot);
          const listed = catalog.has(row.server_id);
          if ((!listed && row.status !== 'approved') || !isServerRunOnline(row, live)) continue;
          friends[row.uid] = { server_id: row.server_id, name: displayServerName(listed ? row.name : row.approved_name),
            map: live?.map ?? row.map, playlist: live?.playlist ?? row.playlist, player_count: live?.playerCount ?? 0,
            max_players: live?.maxPlayers ?? row.max_players, has_password: Boolean(row.locked) };
        }
        return json({ friends });
      }
      if ((path === '/client/inbox' && request.method === 'GET') ||
          (path === '/client/inbox/claim' && request.method === 'POST')) {
        const uid = uidOf(params.get('id'));
        await clientAuth(db, uid, bearerToken(request));
        if (request.method === 'GET') return await readCommendationInbox(db, uid, params.get('before'));
        return await claimCommendation(request, db, uid, starter);
      }
      if (path === '/client/write_persistence' && request.method === 'POST') return await saveLocal(request, db, params);

      if (request.method === 'POST' && ['/server/status-probe/jobs', '/server/status-probe/sent'].includes(path)) {
        return await handleProbeRunner(request, env, path, catalog, registeredServerKey);
      }

      if (path.startsWith('/server/') || path === '/accounts/write_persistence') {
        if (path === '/accounts/write_persistence' && request.method === 'POST' && !params.get('serverId') && !request.headers.has('Authorization')) {
          // The stock client writes from its local lobby. It has no shared-write grant.
          return new Response(null, { status: 204, headers: noStore });
        }
        if (path === '/server/ttdm_authorize' && request.method === 'POST') {
          const trace = request.headers.get('X-TTDM-Request-Id') ?? '';
          const requestId = /^[a-f0-9]{8}-(?:[a-f0-9]{4}-){3}[a-f0-9]{12}$/.test(trace) ? trace : null;
          let stage = 'server_auth';
          try {
            const server = await serverAuth(request, env, db, false);
            stage = 'upload_quota';
            return await authorizeTtdmUpload(db, server);
          } catch (error) {
            // D1 errors may include bound values. Only record a fixed category.
            if (!(error instanceof ApiError) || error.status >= 500) {
              const category = String(error?.message ?? '').includes('D1_ERROR') ? 'd1' : 'internal';
              console.error('TTDM authorization failed', { requestId, stage, category });
            }
            throw error;
          }
        }
        const server = await serverAuth(request, env, db);
        if (path === '/server/add_server' && request.method === 'POST') return await register(request, db, server, params);
        if (path === '/server/heartbeat' && request.method === 'POST') return await recordServerHeartbeat(db, server);
        if (path === '/server/password' && request.method === 'POST') {
          const bytes = await readBody(request, 1024);
          const body = await new Response(bytes).json().catch(() => null);
          const digest = await passwordHash(server, body?.password);
          const result = await query(db, 'UPDATE server_runs SET password_hash = ? WHERE server_id = ? AND boot_id = ? AND stopped_at IS NULL',
            digest, server.id, server.boot).run();
          if (!result.meta.changes) fail(409, 'UNAUTHORIZED_GAMESERVER', 'This server run is no longer current');
          return json({ success: true });
        }
        if (path === '/server/remove_server' && request.method === 'DELETE') {
          await query(db, 'UPDATE server_runs SET stopped_at = ? WHERE server_id = ? AND boot_id = ? AND stopped_at IS NULL', now(), server.id, server.boot).run();
          const hub = serverHubStub(env);
          if (hub) {
            const cleanup = Promise.resolve()
              .then(() => hub.disconnectServer(server.id, server.boot))
              .catch(error => {
                console.error('Failed to disconnect server socket:', error);
              });
            if (ctx?.waitUntil) ctx.waitUntil(cleanup);
            else await cleanup;
          }
          return json({ success: true });
        }
        const running = await query(db, 'SELECT map, playlist, max_players FROM server_runs WHERE server_id = ? AND boot_id = ? AND stopped_at IS NULL', server.id, server.boot).first();
        if (!running) fail(403, 'UNAUTHORIZED_GAMESERVER', 'Game server run has ended');
        if (path === '/server/ws') {
          if (request.method !== 'GET') return json({ success: false, error: { enum: 'BAD_REQUEST', msg: 'Unknown route or method' } }, 404);
          if (request.headers.get('Upgrade')?.toLowerCase() !== 'websocket') {
            return json({ success: false, error: { enum: 'BAD_REQUEST', msg: 'Expected WebSocket upgrade' } }, 426);
          }
          const hub = serverHubStub(env);
          if (!hub) fail(503, 'INTERNAL_SERVER_ERROR', 'Server hub is unavailable');
          const headers = new Headers(request.headers);
          headers.set('X-EastStar-Hub-Server', server.id);
          headers.set('X-EastStar-Hub-Boot', server.boot);
          headers.set('X-EastStar-Hub-MaxPlayers', String(running.max_players));
          headers.set('X-EastStar-Hub-Map', encodeURIComponent(running.map ?? ''));
          headers.set('X-EastStar-Hub-Playlist', encodeURIComponent(running.playlist ?? ''));
          return await hub.fetch(new Request(request.url, { method: 'GET', headers }));
        }

        if (path === '/server/status-probe/confirm' && request.method === 'POST') {
          return await confirmServerProbe(db, server, params.get('challenge'));
        }
        if (path === '/server/commend' && request.method === 'POST') return await submitCommendation(request, db, server, uidOf);
        if (path === '/server/commend' && request.method === 'DELETE') return await revokeCommendation(request, db, server, uidOf);
        if (path === '/server/reports' && request.method === 'POST') return await submitPlayerReport(request, db, server, uidOf);
        if (path === '/server/anticheat/ban' && request.method === 'POST') return await enforceAimDetection(request, db, server, uidOf);
        if (path === '/accounts/write_persistence' && request.method === 'POST') return await save(request, db, params, server);
        const ticket = params.get('token');
        if (!ticketPattern.test(ticket ?? '')) fail(400, 'BAD_REQUEST', 'Invalid join ticket');
        const scope = [ticket, server.id, server.boot];
        const match = `ticket = ? AND server_id = ? AND boot_id = ? AND EXISTS
          (SELECT 1 FROM server_runs WHERE server_id = joins.server_id AND boot_id = joins.boot_id AND stopped_at IS NULL)`;
        if (path === '/server/connect' && request.method === 'GET') {
          const join = await query(db, `UPDATE joins SET state = 'preparing' WHERE ${match} AND state IN ('pending', 'preparing')
            AND expires > ? RETURNING uid`, ...scope, now()).first();
          if (!join) fail(409, 'CONNECTION_REJECTED', 'Join ticket expired or already used');
          const row = await query(db, 'SELECT data FROM saves WHERE uid = ?', join.uid).first();
          return new Response(new Uint8Array(row?.data ?? starter), { headers: { ...noStore, 'Content-Type': 'application/octet-stream' } });
        }
        if (path === '/server/connect' && request.method === 'POST') {
          const reason = field(params.get('reject') ?? '', 128);
          const time = now();
          const result = await query(db, `UPDATE joins SET state = ?, reject_reason = ? WHERE ${match}
            AND expires > ? AND state IN ('pending', 'preparing') AND (state = 'preparing' OR ? <> '')`,
          reason ? 'rejected' : 'ready', reason, ...scope, time, reason).run();
          if (!result.meta.changes) {
            // The first ready response may be lost even after the update commits.
            const alreadyReady = !reason && await query(db, `SELECT 1 FROM joins WHERE ${match}
              AND ((state = 'ready' AND expires > ?) OR state = 'active')`, ...scope, time).first();
            if (!alreadyReady) fail(409, 'CONNECTION_REJECTED', 'Join ticket expired or already processed');
          }
          return json({ success: true });
        }
        if (path === '/server/activate' && request.method === 'POST') {
          const result = await query(db, `UPDATE joins SET state = 'active', expires = 0 WHERE ${match}
            AND state IN ('ready', 'active')`, ...scope).run();
          if (!result.meta.changes) fail(409, 'CONNECTION_REJECTED', 'Join ticket expired');
          return json({ success: true });
        }
      }
      return json({ success: false, error: { enum: 'BAD_REQUEST', msg: 'Unknown route or method' } }, 404);
    } catch (error) {
      if (error instanceof ApiError) return json({ success: false, error: { enum: error.code, msg: error.message } }, error.status);
      return json({ success: false, error: { enum: 'INTERNAL_SERVER_ERROR', msg: 'EastStar is temporarily unavailable' } }, 503);
    }
  };
}
