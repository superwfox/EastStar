import { resolve4 } from 'node:dns/promises';
import { isPublicIPv4 } from './registry.mjs';

const encoder = new TextEncoder();
const persistenceLimit = 0xddcd;
const ticketPattern = /^[a-f0-9]{31}$/;
const noStore = { 'Cache-Control': 'no-store' };

class ApiError extends Error {
  constructor(status, code, message) {
    super(message);
    this.status = status;
    this.code = code;
  }
}

function fail(status, code, message) {
  throw new ApiError(status, code, message);
}

function json(value, status = 200) {
  return Response.json(value, { status, headers: noStore });
}

function randomHex(length) {
  return hex(crypto.getRandomValues(new Uint8Array(Math.ceil(length / 2)))).slice(0, length);
}

function hex(bytes) {
  return Array.from(bytes, byte => byte.toString(16).padStart(2, '0')).join('');
}

async function hash(value) {
  const bytes = typeof value === 'string' ? encoder.encode(value) : value;
  return hex(new Uint8Array(await crypto.subtle.digest('SHA-256', bytes)));
}

async function sign(secret, text) {
  const key = await crypto.subtle.importKey('raw', encoder.encode(secret), { name: 'HMAC', hash: 'SHA-256' }, false, ['sign']);
  return new Uint8Array(await crypto.subtle.sign('HMAC', key, encoder.encode(text)));
}

function safeEqual(left, right) {
  if (typeof left !== 'string' || typeof right !== 'string' || left.length !== right.length) return false;
  let mismatch = 0;
  for (let i = 0; i < left.length; i++) mismatch |= left.charCodeAt(i) ^ right.charCodeAt(i);
  return mismatch === 0;
}

const now = () => Math.floor(Date.now() / 1000);

function uidOf(value) {
  if (!/^[1-9][0-9]{0,19}$/.test(value ?? '') || BigInt(value) > 18446744073709551615n) {
    fail(400, 'BAD_REQUEST', 'Invalid EA account ID');
  }
  return value;
}

function field(value, maximum) {
  if (typeof value !== 'string' || encoder.encode(value).byteLength > maximum || /[\u0000-\u001f\u007f]/.test(value)) {
    fail(400, 'BAD_REQUEST', 'Invalid server metadata');
  }
  return value;
}

function query(db, sql, ...parameters) {
  return db.prepare(sql).bind(...parameters);
}

async function readForm(request, limit) {
  if (!request.body || Number(request.headers.get('Content-Length')) > limit) fail(413, 'BAD_REQUEST', 'Request body too large');
  const reader = request.body.getReader();
  const pieces = [];
  let size = 0;
  try {
    for (;;) {
      const { done, value } = await reader.read();
      if (done) break;
      size += value.byteLength;
      if (size > limit) {
        await reader.cancel();
        fail(413, 'BAD_REQUEST', 'Request body too large');
      }
      pieces.push(value);
    }
  } finally {
    reader.releaseLock();
  }
  const contentType = request.headers.get('Content-Type');
  const headers = contentType ? { 'Content-Type': contentType } : undefined;
  // Multipart boundaries are case-sensitive. Blob.type would lowercase them.
  try {
    return await new Response(new Blob(pieces), { headers }).formData();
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
  const starter = Uint8Array.from(atob(starterData), byte => byte.charCodeAt(0));

  async function clientAuth(db, uid, token) {
    if (!/^[a-f0-9]{32}$/.test(token ?? '')) fail(401, 'INVALID_MASTERSERVER_TOKEN', 'Sign in to EastStar again');
    const player = await query(db, 'SELECT uid, username FROM players WHERE uid = ? AND token_hash = ? AND token_expires > ?',
      uid, await hash(token), now()).first();
    if (!player) fail(401, 'INVALID_MASTERSERVER_TOKEN', 'Sign in to EastStar again');
    return player;
  }

  function serverAuth(request, env) {
    const id = request.headers.get('X-EastStar-Server');
    const boot = request.headers.get('X-EastStar-Boot');
    const bearer = request.headers.get('Authorization')?.match(/^Bearer ([a-f0-9]{64})$/)?.[1];
    if (!catalog.has(id) || !/^[a-f0-9]{32}$/.test(boot ?? '') || !bearer) {
      fail(403, 'UNAUTHORIZED_GAMESERVER', 'Game server is not authorized');
    }
    const key = JSON.parse(env.SERVER_KEYS ?? '{}')[id];
    if (!safeEqual(bearer, key)) fail(403, 'UNAUTHORIZED_GAMESERVER', 'Game server is not authorized');
    return { id, boot, key };
  }

  async function register(request, db, server, params) {
    const entry = catalog.get(server.id);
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

    const values = [addresses[0], entry.port, field(params.get('name') ?? '', 63), field(params.get('description') ?? '', 1024),
      field(params.get('map') ?? '', 31), field(params.get('playlist') ?? '', 31), maximum,
      params.get('password') ? await hash(`${server.key}:${field(params.get('password'), 128)}`) : '', mods, now()];
    const [, result] = await db.batch([
      query(db, 'INSERT OR IGNORE INTO server_boots (server_id, boot_id) VALUES (?, ?)', server.id, server.boot),
      query(db, `INSERT INTO server_runs (server_id, boot_id, generation, address, port, name, description, map, playlist, max_players,
               password_hash, mods, started_at)
        SELECT ?, ?, generation, ?, ?, ?, ?, ?, ?, ?, ?, ?, ? FROM server_boots WHERE server_id = ? AND boot_id = ?
        ON CONFLICT (server_id) DO UPDATE SET boot_id = excluded.boot_id, generation = excluded.generation,
          address = excluded.address, port = excluded.port, name = excluded.name, description = excluded.description, map = excluded.map,
          playlist = excluded.playlist, max_players = excluded.max_players, password_hash = excluded.password_hash, mods = excluded.mods,
          started_at = excluded.started_at, stopped_at = NULL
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
    const id = params.get('server');
    const server = catalog.has(id) && await query(db, 'SELECT * FROM server_runs WHERE server_id = ? AND stopped_at IS NULL', id).first();
    const secret = JSON.parse(env.SERVER_KEYS ?? '{}')[id];
    if (!server || !secret) fail(404, 'GAMESERVER_NOT_FOUND', 'The game server is unavailable');
    if (server.password_hash && !safeEqual(server.password_hash, await hash(`${secret}:${field(params.get('password') ?? '', 128)}`))) {
      fail(403, 'UNAUTHORIZED_PWD', 'Incorrect server password');
    }
    if (params.get('stage') === 'check') return json({ success: true, ip: server.address, port: server.port, authToken: '' });
    const [previous] = (await query(db, `SELECT server_id FROM joins WHERE uid = ? AND state IN ('pending', 'preparing', 'ready', 'active')`, uid).all()).results;
    const time = now();
    const ticket = randomHex(31);
    const expires = time + 30;
    const [, result] = await db.batch([
      query(db, `UPDATE joins SET state = 'closed', expires = ? WHERE uid = ? AND state IN ('pending', 'preparing', 'ready', 'active')
        AND (state = 'pending' OR (state <> 'active' AND expires <= ?) OR server_id = ? OR NOT EXISTS
        (SELECT 1 FROM server_runs WHERE server_id = joins.server_id AND boot_id = joins.boot_id AND stopped_at IS NULL))`,
      time + 600, uid, time, previous && !catalog.has(previous.server_id) ? previous.server_id : ''),
      query(db, `INSERT OR IGNORE INTO joins (ticket, uid, server_id, boot_id, state, expires)
        SELECT ?, ?, server_id, boot_id, 'pending', ? FROM server_runs WHERE server_id = ? AND boot_id = ? AND stopped_at IS NULL`,
      ticket, uid, expires, id, server.boot_id),
      query(db, `DELETE FROM joins WHERE ticket IN
        (SELECT ticket FROM joins WHERE expires BETWEEN 1 AND ? AND state IN ('pending', 'preparing', 'ready', 'closed', 'rejected') LIMIT 32)`, time - 600)
    ]);
    if (!result.meta.changes) fail(409, 'SAVE_PENDING', 'The previous server has not confirmed your final save. Try again after leaving it.');
    const payload = `{"type":"connect","token":${JSON.stringify(ticket)},"uid":${uid},"username":${JSON.stringify(player.username)},"time":${time},"expires":${expires}}`;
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
    const [, update, receipt] = await db.batch([
      query(db, `INSERT INTO saves (uid, data, saved_at) SELECT uid, ?, ? FROM joins WHERE ${guard}
        ON CONFLICT (uid) DO UPDATE SET data = excluded.data, saved_at = excluded.saved_at`, data, time, ...scope, sequence, time),
      query(db, `UPDATE joins SET last_seq = ?, last_hash = ?, state = ?, expires = ? WHERE ${guard}`,
        sequence, digest, final === '1' ? 'closed' : 'active', final === '1' ? time + 600 : 0, ...scope, sequence, time),
      query(db, 'SELECT last_seq, last_hash FROM joins WHERE ticket = ? AND uid = ? AND server_id = ? AND boot_id = ?', ...scope)
    ]);
    if (update.meta.changes || (receipt.results[0]?.last_seq === sequence && receipt.results[0]?.last_hash === digest)) return json({ success: true });
    fail(409, 'UNAUTHORIZED_GAMESERVER', 'Save session has ended or a newer save is already stored');
  }

  async function saveLocal(request, db, params) {
    const uid = uidOf(params.get('id'));
    await clientAuth(db, uid, bearerToken(request));
    const data = await readPersistence(request);
    const time = now();
    const guard = `NOT EXISTS (SELECT 1 FROM joins WHERE uid = ? AND (state = 'active' OR
      (state IN ('pending', 'preparing', 'ready') AND expires > ?)) AND EXISTS
      (SELECT 1 FROM server_runs WHERE server_id = joins.server_id AND boot_id = joins.boot_id AND stopped_at IS NULL))`;
    const result = await query(db,
      `INSERT INTO saves (uid, data, saved_at) SELECT ?, ?, ? WHERE ${guard}
        ON CONFLICT (uid) DO UPDATE SET data = excluded.data, saved_at = excluded.saved_at`,
      uid, data, time, uid, time).run();
    if (!result.meta.changes) fail(409, 'SAVE_PENDING', 'Finish leaving the game server before saving local lobby progress');
    return json({ success: true });
  }

  return async function handle(request, env) {
    const url = new URL(request.url);
    const path = url.pathname;
    const params = url.searchParams;
    if (!/^\/(?:client|server|accounts)\//.test(path)) return env.ASSETS.fetch(request);
    if (env.PUBLIC_HOST && url.hostname !== env.PUBLIC_HOST) return json({ success: false }, 404);
    const db = env.DB;
    try {
      if (path === '/client/servers' && request.method === 'GET') {
        const { results } = await db.prepare('SELECT * FROM server_runs WHERE stopped_at IS NULL ORDER BY name').all();
        const list = results.filter(server => catalog.has(server.server_id)).map(server => ({
          id: server.server_id, name: server.name,
          description: `${server.description}\n最近登记 ${new Date(server.started_at * 1000).toISOString()}`, map: server.map, playlist: server.playlist,
          region: '', playerCount: 0, maxPlayers: server.max_players, hasPassword: Boolean(server.password_hash),
          modInfo: JSON.parse(server.mods), lastRegisteredAt: server.started_at
        }));
        return Response.json(list, { headers: { 'Cache-Control': 'public, max-age=15' } });
      }
      if (path === '/client/mainmenupromos' && request.method === 'GET') return json({});
      if (path === '/client/announcements' && request.method === 'GET') return json({});
      if (path === '/client/origin_auth' && request.method === 'GET') {
        const uid = uidOf(params.get('id'));
        const header = request.headers.get('CF-Ray');
        const ray = /^[a-f0-9]{16,32}(?:-[A-Z0-9]{3,5})?$/i.test(header ?? '') ? header : null;
        const username = await verifyEA(uid, params.get('token'), ray);
        const token = randomHex(32);
        await query(db, `INSERT INTO players VALUES (?, ?, ?, ?) ON CONFLICT (uid) DO UPDATE SET username = excluded.username,
          token_hash = excluded.token_hash, token_expires = excluded.token_expires`, uid, username, await hash(token), now() + 86400).run();
        return json({ success: true, token });
      }
      if (path === '/client/auth_with_self' && request.method === 'POST') {
        const uid = uidOf(params.get('id'));
        await clientAuth(db, uid, params.get('playerToken'));
        const row = await query(db, 'SELECT data FROM saves WHERE uid = ?', uid).first();
        return json({ success: true, id: uid, authToken: randomHex(31), persistentData: Array.from(row?.data ?? starter) });
      }
      if (path === '/client/auth_with_server' && request.method === 'POST') return await beginJoin(db, env, params);
      if (path === '/client/join_status' && request.method === 'POST') {
        const uid = uidOf(params.get('id'));
        await clientAuth(db, uid, bearerToken(request));
        const join = await query(db, 'SELECT state, expires, reject_reason FROM joins WHERE ticket = ? AND uid = ?', params.get('ticket'), uid).first();
        if (!join || (join.state !== 'active' && join.expires <= now())) fail(404, 'CONNECTION_REJECTED', 'Join ticket expired');
        return json({ success: true, state: join.state, reason: join.reject_reason });
      }
      if (path === '/client/write_persistence' && request.method === 'POST') return await saveLocal(request, db, params);

      if (path.startsWith('/server/') || path === '/accounts/write_persistence') {
        if (path === '/accounts/write_persistence' && request.method === 'POST' && !params.get('serverId') && !request.headers.has('Authorization')) {
          // The stock client writes from its local lobby. It has no shared-write grant.
          return new Response(null, { status: 204, headers: noStore });
        }
        const server = serverAuth(request, env);
        if (path === '/server/add_server' && request.method === 'POST') return await register(request, db, server, params);
        if (path === '/server/remove_server' && request.method === 'DELETE') {
          await query(db, 'UPDATE server_runs SET stopped_at = ? WHERE server_id = ? AND boot_id = ? AND stopped_at IS NULL', now(), server.id, server.boot).run();
          return json({ success: true });
        }
        const running = await query(db, 'SELECT 1 FROM server_runs WHERE server_id = ? AND boot_id = ? AND stopped_at IS NULL', server.id, server.boot).first();
        if (!running) fail(403, 'UNAUTHORIZED_GAMESERVER', 'Game server run has ended');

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
          const result = await query(db, `UPDATE joins SET state = ?, reject_reason = ? WHERE ${match}
            AND expires > ? AND state IN ('pending', 'preparing') AND (state = 'preparing' OR ? <> '')`,
          reason ? 'rejected' : 'ready', reason, ...scope, now(), reason).run();
          if (!result.meta.changes) fail(409, 'CONNECTION_REJECTED', 'Join ticket expired or already processed');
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
