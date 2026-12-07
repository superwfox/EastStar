import { DatabaseSync } from 'node:sqlite';
import { readdirSync, readFileSync } from 'node:fs';
import { registerHooks } from 'node:module';
import assert from 'node:assert/strict';
import test from 'node:test';
import { createMaster } from '../src/master.mjs';
import { validateRegistry } from '../src/registry.mjs';
import { hash, now } from '../src/runtime.mjs';
import { scheduleServerProbes } from '../src/server-probes.mjs';

registerHooks({
  resolve(specifier, context, nextResolve) {
    if (specifier === 'cloudflare:workers') {
      return { shortCircuit: true, url: 'cloudflare-workers-mock://DurableObject' };
    }
    return nextResolve(specifier, context);
  },
  load(url, context, nextLoad) {
    if (url === 'cloudflare-workers-mock://DurableObject') {
      return {
        shortCircuit: true,
        format: 'module',
        source: 'export class DurableObject { constructor(ctx, env) { this.ctx = ctx; this.env = env; } }'
      };
    }
    return nextLoad(url, context);
  }
});

const { ServerStatusHub } = await import('../src/server-hub.mjs');

function isolatedDatabase() {
  const sqlite = new DatabaseSync(':memory:');
  const migrations = new URL('../migrations/', import.meta.url);
  for (const file of readdirSync(migrations).filter(file => file.endsWith('.sql')).sort()) {
    sqlite.exec(readFileSync(new URL(file, migrations), 'utf8'));
  }
  class Statement {
    constructor(sql, params = []) { this.sql = sql; this.params = params; }
    bind(...params) { return new Statement(this.sql, params.map(value => value instanceof ArrayBuffer ? new Uint8Array(value) : value)); }
    all() { return { results: sqlite.prepare(this.sql).all(...this.params) }; }
    first() { return sqlite.prepare(this.sql).get(...this.params) ?? null; }
    run() { return { meta: sqlite.prepare(this.sql).run(...this.params), results: [] }; }
  }
  return {
    sqlite,
    prepare: sql => new Statement(sql),
    async batch(statements) {
      sqlite.exec('BEGIN');
      try {
        const result = statements.map(statement => /^\s*(SELECT|WITH)\b/i.test(statement.sql) ? statement.all() : statement.run());
        sqlite.exec('COMMIT');
        return result;
      } catch (error) {
        sqlite.exec('ROLLBACK');
        throw error;
      }
    }
  };
}

class MockSocket {
  constructor() {
    this.tags = [];
    this.attachment = null;
    this.sent = [];
    this.closed = null;
  }
  send(data) {
    if (this.closed) throw new Error('Socket is closed');
    this.sent.push(data);
  }
  close(code, reason) {
    if (this.closed) return;
    this.closed = { code, reason };
  }
  serializeAttachment(value) {
    this.attachment = structuredClone(value);
  }
  deserializeAttachment() {
    return this.attachment ? structuredClone(this.attachment) : null;
  }
}

function mockHubContext() {
  const sockets = new Set();
  return {
    autoResponse: null,
    sockets,
    setWebSocketAutoResponse(pair) {
      this.autoResponse = pair;
    },
    acceptWebSocket(ws, tags = []) {
      ws.tags = [...tags];
      sockets.add(ws);
    },
    getWebSockets(tag) {
      return [...sockets].filter(ws => !ws.closed && (!tag || ws.tags.includes(tag)));
    }
  };
}

test('ServerStatusHub manages hibernation sockets, state validation, replacement, and kick broadcasts', async t => {
  const initialTime = Date.UTC(2026, 11, 6, 8);
  t.mock.timers.enable({ apis: ['Date'], now: initialTime });
  const OriginalWebSocketPair = globalThis.WebSocketPair;
  const OriginalPairClass = globalThis.WebSocketRequestResponsePair;
  const OriginalResponse = globalThis.Response;
  t.after(() => {
    globalThis.WebSocketPair = OriginalWebSocketPair;
    globalThis.WebSocketRequestResponsePair = OriginalPairClass;
    globalThis.Response = OriginalResponse;
  });

  globalThis.WebSocketPair = class {
    constructor() {
      this[0] = new MockSocket();
      this[1] = new MockSocket();
    }
  };
  globalThis.WebSocketRequestResponsePair = class {
    constructor(request, response) {
      this.request = request;
      this.response = response;
    }
  };
  globalThis.Response = class extends OriginalResponse {
    constructor(body, init) {
      if (init?.status === 101) {
        return { status: 101, webSocket: init.webSocket, headers: new Headers() };
      }
      super(body, init);
    }
  };

  const ctx = mockHubContext();
  const hub = new ServerStatusHub(ctx, {});
  assert.equal(ctx.autoResponse.request, '{"type":"ping"}');
  assert.equal(ctx.autoResponse.response, '{"type":"pong"}');

  const idA = '1'.repeat(32);
  const bootA1 = '2'.repeat(32);
  const bootA2 = '3'.repeat(32);
  const idB = '4'.repeat(32);
  const bootB = '5'.repeat(32);

  const nonWs = await hub.fetch(new Request('https://eaststar.example/server/ws'));
  assert.equal(nonWs.status, 426);

  const connect = (serverId, bootId, maxPlayers = 16, map = 'mp_angel_city', playlist = 'aitdm') =>
    hub.fetch(new Request('https://eaststar.example/server/ws', {
      headers: {
        Upgrade: 'websocket',
        'X-EastStar-Hub-Server': serverId,
        'X-EastStar-Hub-Boot': bootId,
        'X-EastStar-Hub-MaxPlayers': String(maxPlayers),
        'X-EastStar-Hub-Map': encodeURIComponent(map),
        'X-EastStar-Hub-Playlist': encodeURIComponent(playlist)
      }
    }));

  const res1 = await connect(idA, bootA1);
  assert.equal(res1.status, 101);
  const [wsA1] = ctx.getWebSockets(idA);
  assert.deepEqual(wsA1.deserializeAttachment(), {
    serverId: idA,
    bootId: bootA1,
    playerCount: 0,
    maxPlayers: 16,
    map: 'mp_angel_city',
    playlist: 'aitdm',
    updatedAt: Math.floor(initialTime / 1000)
  });

  t.mock.timers.setTime(initialTime + 15000);
  await hub.webSocketMessage(wsA1, JSON.stringify({
    type: 'state',
    playerCount: 9,
    maxPlayers: 12,
    map: 'mp_glitch',
    playlist: 'ttdm'
  }));
  assert.deepEqual(hub.getSnapshot()[idA], {
    serverId: idA,
    bootId: bootA1,
    playerCount: 9,
    maxPlayers: 12,
    map: 'mp_glitch',
    playlist: 'ttdm',
    updatedAt: Math.floor((initialTime + 15000) / 1000)
  });

  // Invalid state fields must be ignored without corrupting valid attachment.
  await hub.webSocketMessage(wsA1, JSON.stringify({
    type: 'state',
    playerCount: 256,
    maxPlayers: 12,
    map: 'mp_glitch',
    playlist: 'ttdm'
  }));
  await hub.webSocketMessage(wsA1, JSON.stringify({
    type: 'state',
    playerCount: 5,
    maxPlayers: 12,
    map: 'bad\nmap',
    playlist: 'ttdm'
  }));
  assert.equal(hub.getSnapshot()[idA].playerCount, 9);

  // Same serverId reconnect closes old socket, marks replaced: true, and replaces it.
  const res2 = await connect(idA, bootA2, 10, 'mp_eden', 'lts');
  assert.equal(res2.status, 101);
  assert.deepEqual(wsA1.closed, { code: 1000, reason: 'replaced' });
  assert.equal(wsA1.deserializeAttachment().replaced, true);
  const [wsA2] = ctx.getWebSockets(idA);
  assert.notEqual(wsA2, wsA1);
  assert.equal(hub.getSnapshot()[idA].bootId, bootA2);

  // Even while a closing socket remains visible in getWebSockets(), replaced: true excludes it from snapshots and kicks.
  const staleClosing = wsA1;
  staleClosing.closed = null;
  staleClosing.serializeAttachment({ ...staleClosing.deserializeAttachment(), updatedAt: Math.floor((initialTime + 60000) / 1000) });
  assert.equal(hub.getSnapshot()[idA].bootId, bootA2);
  assert.equal(hub.broadcastKick('1000123455'), 1);
  await hub.webSocketMessage(staleClosing, JSON.stringify({
    type: 'state', playerCount: 15, maxPlayers: 16, map: 'mp_glitch', playlist: 'ttdm'
  }));
  assert.equal(hub.getSnapshot()[idA].bootId, bootA2);
  staleClosing.closed = { code: 1000, reason: 'replaced' };

  // Oversized frame closes the offending socket.
  await connect(idB, bootB);
  const [wsB] = ctx.getWebSockets(idB);
  await hub.webSocketMessage(wsB, 'x'.repeat(1025));
  assert.deepEqual(wsB.closed, { code: 1008, reason: 'invalid_frame' });
  assert.equal(hub.getSnapshot()[idB], undefined);

  // disconnectServer filters by serverId and optional bootId, marks replaced: true, and excludes from getSnapshot().
  const bootB2 = '6'.repeat(32);
  await connect(idB, bootB2, 14, 'mp_box', 'ctf');
  const [wsB2] = ctx.getWebSockets(idB);
  assert.equal(hub.disconnectServer('invalid-id'), 0);
  assert.equal(hub.disconnectServer(idB, 'bad-boot'), 0);
  assert.equal(hub.disconnectServer(idB, bootB), 0);
  assert.equal(wsB2.closed, null);
  assert.equal(hub.disconnectServer(idB, bootB2), 1);
  assert.deepEqual(wsB2.closed, { code: 1000, reason: 'replaced' });
  assert.equal(wsB2.deserializeAttachment().replaced, true);
  assert.equal(hub.getSnapshot()[idB], undefined);

  // disconnectServer without bootId closes any active socket for that serverId.
  await connect(idB, bootB2, 14, 'mp_box', 'ctf');
  const [wsB3] = ctx.getWebSockets(idB);
  assert.equal(hub.disconnectServer(idB), 1);
  assert.deepEqual(wsB3.closed, { code: 1000, reason: 'replaced' });
  assert.equal(wsB3.deserializeAttachment().replaced, true);
  assert.equal(hub.getSnapshot()[idB], undefined);

  // Kick broadcasts to all connected active sockets and ignores invalid UIDs.
  assert.equal(hub.broadcastKick('not-a-uid'), 0);
  assert.equal(hub.broadcastKick('1000123456'), 1);
  assert.deepEqual(wsA2.sent, ['{"type":"kick","uid":"1000123455"}', '{"type":"kick","uid":"1000123456"}']);

  // Close & error safely clean up.
  await hub.webSocketClose(wsA2, 1005, '');
  assert.equal(ctx.getWebSockets().length, 0);
  assert.deepEqual(hub.getSnapshot(), {});
});

test('WS auth gate, live snapshot merge, UDP veto precedence, edge cache isolation, and ban kicks', async t => {
  const initialTime = Date.UTC(2026, 11, 6, 8);
  t.mock.timers.enable({ apis: ['Date'], now: initialTime });
  const db = isolatedDatabase();
  t.after(() => db.sqlite.close());

  const idA = '1'.repeat(32);
  const bootA = '2'.repeat(32);
  const idB = '3'.repeat(32);
  const bootB = '4'.repeat(32);
  const key = 'a'.repeat(64);
  const probeToken = 'b'.repeat(64);
  const playerToken = 'c'.repeat(32);
  const reviewerToken = 'd'.repeat(64);
  const uid = '18446744073709551612';

  const catalog = validateRegistry([
    { id: idA, owner: 'maintainer', host: '1.1.1.1', port: 37015 },
    { id: idB, owner: 'maintainer', host: '1.0.0.1', port: 37016 }
  ]);

  let snapshot = {};
  const hubFetches = [];
  const kickedUids = [];
  const disconnectedServers = [];
  let failKick = false;
  let failDisconnect = false;

  const hubStub = {
    async fetch(request) {
      hubFetches.push({
        url: request.url,
        server: request.headers.get('X-EastStar-Hub-Server'),
        boot: request.headers.get('X-EastStar-Hub-Boot'),
        maxPlayers: request.headers.get('X-EastStar-Hub-MaxPlayers'),
        map: request.headers.get('X-EastStar-Hub-Map'),
        playlist: request.headers.get('X-EastStar-Hub-Playlist')
      });
      return new Response(JSON.stringify({ ok: true }), { status: 200 });
    },
    async getSnapshot() {
      return structuredClone(snapshot);
    },
    async disconnectServer(serverId, bootId) {
      disconnectedServers.push({ serverId, bootId });
      if (failDisconnect) throw new Error('DO unavailable');
      return 1;
    },
    async broadcastKick(targetUid) {
      kickedUids.push(targetUid);
      if (failKick) throw new Error('DO unavailable');
      return 1;
    }
  };

  const env = {
    DB: db,
    SERVER_KEYS: JSON.stringify({ [idA]: key, [idB]: key }),
    EASTSTAR_PROBE_TOKEN: probeToken,
    EASTSTAR_SITE_ORIGIN: 'https://eaststar.example',
    EASTSTAR_REVIEWER_GITHUB_IDS: '42',
    SERVER_HUB: {
      idFromName(name) {
        assert.equal(name, 'global');
        return 'global-hub-id';
      },
      get(id) {
        assert.equal(id, 'global-hub-id');
        return hubStub;
      }
    }
  };

  const handle = createMaster(catalog, '');
  const waits = [];
  const ctx = { waitUntil: promise => waits.push(promise) };
  const req = (path, options = {}, requestCtx = ctx) =>
    handle(new Request('https://eaststar.example' + path, options), env, requestCtx);

  const authA = { Authorization: 'Bearer ' + key, 'X-EastStar-Server': idA, 'X-EastStar-Boot': bootA };
  const runner = { Authorization: 'Bearer ' + probeToken };

  db.sqlite.prepare('INSERT INTO players (uid, username, token_hash, token_expires) VALUES (?, ?, ?, ?)')
    .run(uid, 'Pilot', await hash(playerToken), now() + 86400);
  db.sqlite.prepare('INSERT INTO site_sessions VALUES (?, ?, ?, ?)')
    .run(await hash(reviewerToken), '42', 'reviewer', now() + 86400);

  const insertRun = db.sqlite.prepare(`INSERT INTO server_runs
    (server_id, boot_id, generation, address, port, name, description, map, playlist, max_players, password_hash, mods, started_at)
    VALUES (?, ?, 1, ?, ?, ?, '', ?, ?, ?, '', '{"Mods":[]}', ?)`);
  insertRun.run(idA, bootA, '1.1.1.1', 37015, 'Live WS Server', 'mp_angel_city', 'aitdm', 12, now());
  insertRun.run(idB, bootB, '1.0.0.1', 37016, 'Legacy HTTP Server', 'mp_eden', 'lts', 10, now());

  // 1. /server/ws auth gating must return 403 without ever touching SERVER_HUB.
  assert.equal((await req('/server/ws', { headers: { Upgrade: 'websocket' } })).status, 403);
  assert.equal((await req('/server/ws', {
    headers: { ...authA, Authorization: 'Bearer ' + 'f'.repeat(64), Upgrade: 'websocket' }
  })).status, 403);
  assert.equal((await req('/server/ws', {
    headers: { ...authA, 'X-EastStar-Boot': '9'.repeat(32), Upgrade: 'websocket' }
  })).status, 403);
  assert.equal(hubFetches.length, 0);

  // Authenticated without Upgrade: websocket returns 426 without touching DO.
  assert.equal((await req('/server/ws', { headers: authA })).status, 426);
  assert.equal(hubFetches.length, 0);

  // Authenticated WS upgrade overwrites forged hub headers and reaches DO.
  const wsRes = await req('/server/ws', {
    headers: {
      ...authA,
      Upgrade: 'websocket',
      'X-EastStar-Hub-Server': '9'.repeat(32),
      'X-EastStar-Hub-MaxPlayers': '99'
    }
  });
  assert.equal(wsRes.status, 200);
  assert.deepEqual(hubFetches, [{
    url: 'https://eaststar.example/server/ws',
    server: idA,
    boot: bootA,
    maxPlayers: '12',
    map: 'mp_angel_city',
    playlist: 'aitdm'
  }]);

  // 2. Live DO snapshot overrides /client/servers & /api/site/servers; stale bootId falls back to D1.
  snapshot = {
    [idA]: { serverId: idA, bootId: bootA, playerCount: 7, maxPlayers: 16, map: 'mp_glitch', playlist: 'ttdm', updatedAt: now() + 5 },
    [idB]: { serverId: idB, bootId: 'f'.repeat(32), playerCount: 4, maxPlayers: 8, map: 'mp_box', playlist: 'ctf', updatedAt: now() + 5 }
  };

  const clientServers = await req('/client/servers');
  assert.equal(clientServers.headers.get('Cache-Control'), 'public, max-age=15');
  const clientList = await clientServers.json();
  const clientA = clientList.find(s => s.id === idA);
  const clientB = clientList.find(s => s.id === idB);
  assert.equal(clientA.playerCount, 7);
  assert.equal(clientA.maxPlayers, 16);
  assert.equal(clientA.map, 'mp_glitch');
  assert.equal(clientA.playlist, 'ttdm');
  assert.equal(clientB.playerCount, 0);
  assert.equal(clientB.maxPlayers, 10);
  assert.equal(clientB.map, 'mp_eden');
  assert.equal(clientB.playlist, 'lts');

  // 3. Past 180s without HTTP heartbeat: WS-connected server A stays online; legacy server B goes offline.
  t.mock.timers.setTime(initialTime + 200000);
  snapshot[idA].updatedAt = now();
  const afterTimeoutClient = await req('/client/servers').then(r => r.json());
  assert.deepEqual(afterTimeoutClient.map(s => s.id), [idA]);
  assert.equal((await req('/client/auth_with_server?' + new URLSearchParams({
    id: uid, playerToken, server: idA, stage: 'check'
  }), { method: 'POST' })).status, 200);

  const sitePublicRes = await req('/api/site/servers');
  assert.equal(sitePublicRes.headers.get('Cache-Control'), 'public, max-age=15');
  const sitePublic = await sitePublicRes.json();
  const siteA = sitePublic.servers.find(s => s.id === idA);
  const siteB = sitePublic.servers.find(s => s.id === idB);
  assert.equal(siteA.online, true);
  assert.equal(siteA.liveConnected, true);
  assert.equal(siteA.playerCount, 7);
  assert.equal(siteA.maxPlayers, 16);
  assert.equal(siteA.map, 'mp_glitch');
  assert.equal(siteA.playlist, 'ttdm');
  assert.equal(siteA.updatedAt, snapshot[idA].updatedAt);
  assert.equal(siteB.online, false);
  assert.equal(siteB.liveConnected, false);
  assert.equal(siteB.playerCount, null);

  // 4. Edge cache isolation: public uses caches.default; reviewer always gets no-store and never poisons cache.
  const originalCaches = globalThis.caches;
  const cacheStore = new Map();
  let cacheMatches = 0;
  let cachePuts = 0;
  globalThis.caches = {
    default: {
      async match(keyReq) {
        cacheMatches++;
        const hit = cacheStore.get(keyReq.url);
        return hit ? hit.clone() : undefined;
      },
      async put(keyReq, res) {
        cachePuts++;
        cacheStore.set(keyReq.url, res.clone());
      }
    }
  };
  try {
    const firstPublic = await req('/api/site/servers');
    await Promise.all(waits.splice(0));
    assert.equal(firstPublic.headers.get('Cache-Control'), 'public, max-age=15');
    assert.equal(cachePuts, 1);

    const reviewerRes = await req('/api/site/servers', {
      headers: { Cookie: `__Host-eaststar_web=${reviewerToken}` }
    });
    await Promise.all(waits.splice(0));
    assert.equal(reviewerRes.headers.get('Cache-Control'), 'no-store');
    const reviewerBody = await reviewerRes.json();
    assert.equal(reviewerBody.canViewAddresses, true);
    assert.equal(reviewerBody.servers.find(s => s.id === idA).host, '1.1.1.1');
    assert.equal(cachePuts, 1);
    assert.equal(cacheMatches, 1);

    const cachedPublic = await req('/api/site/servers');
    assert.equal(cacheMatches, 2);
    const cachedBody = await cachedPublic.json();
    assert.equal(cachedBody.canViewAddresses, false);
    assert.equal(Object.hasOwn(cachedBody.servers.find(s => s.id === idA), 'host'), false);
  } finally {
    globalThis.caches = originalCaches;
  }

  // 5. Three failed UDP probes veto WS live connection on all endpoints.
  for (let round = 1; round <= 3; round++) {
    const slot = initialTime + 200000 + round * 300000;
    t.mock.timers.setTime(slot);
    await scheduleServerProbes({ scheduledTime: slot }, env);
    const { jobs } = await req('/server/status-probe/jobs', { method: 'POST', headers: runner }).then(r => r.json());
    const jobA = jobs.find(job => job.address === '1.1.1.1');
    assert.ok(jobA);
    await req('/server/status-probe/sent', {
      method: 'POST', headers: runner, body: JSON.stringify({ challenges: [jobA.challenge] })
    });
    t.mock.timers.setTime(slot + 120000);
  }
  snapshot[idA].updatedAt = now();
  const vetoSite = await req('/api/site/servers').then(r => r.json());
  const vetoSiteA = vetoSite.servers.find(s => s.id === idA);
  assert.equal(vetoSiteA.online, false);
  assert.equal(vetoSiteA.reachability, 'no_response');
  assert.equal(vetoSiteA.liveConnected, true);
  assert.equal(vetoSiteA.playerCount, null);
  assert.deepEqual(await req('/client/servers').then(r => r.json()), []);
  assert.equal((await req('/client/auth_with_server?' + new URLSearchParams({
    id: uid, playerToken, server: idA, stage: 'check'
  }), { method: 'POST' })).status, 404);

  // Stopped server run rejects /server/ws with 403 without touching DO, and asynchronously disconnects residual WS.
  const fetchesBeforeStop = hubFetches.length;
  assert.equal((await req('/server/remove_server', { method: 'DELETE', headers: authA })).status, 200);
  await Promise.all(waits.splice(0));
  assert.deepEqual(disconnectedServers, [{ serverId: idA, bootId: bootA }]);
  assert.equal((await req('/server/ws', { headers: { ...authA, Upgrade: 'websocket' } })).status, 403);
  assert.equal(hubFetches.length, fetchesBeforeStop);

  // DO failure during remove_server never fails the DELETE response.
  failDisconnect = true;
  const authB = { Authorization: 'Bearer ' + key, 'X-EastStar-Server': idB, 'X-EastStar-Boot': bootB };
  t.mock.method(console, 'error', () => {});
  assert.equal((await req('/server/remove_server', { method: 'DELETE', headers: authB })).status, 200);
  await Promise.all(waits.splice(0));
  assert.deepEqual(disconnectedServers, [
    { serverId: idA, bootId: bootA },
    { serverId: idB, bootId: bootB }
  ]);
  failDisconnect = false;

  // 6. Reviewer player ban asynchronously triggers broadcastKick(uid), and DO failure never breaks the ban.
  const banHeaders = {
    Origin: 'https://eaststar.example',
    Cookie: `__Host-eaststar_web=${reviewerToken}`,
    'Content-Type': 'application/json'
  };
  const banRes = await req('/api/site/review/player-ban', {
    method: 'POST', headers: banHeaders, body: JSON.stringify({ uid, banned: true })
  });
  assert.equal(banRes.status, 200);
  await Promise.all(waits.splice(0));
  assert.deepEqual(kickedUids, [uid]);

  // Unban does not kick; re-banning when DO throws still succeeds.
  assert.equal((await req('/api/site/review/player-ban', {
    method: 'POST', headers: banHeaders, body: JSON.stringify({ uid, banned: false })
  })).status, 200);
  await Promise.all(waits.splice(0));
  assert.deepEqual(kickedUids, [uid]);

  failKick = true;
  t.mock.method(console, 'error', () => {});
  assert.equal((await req('/api/site/review/player-ban', {
    method: 'POST', headers: banHeaders, body: JSON.stringify({ uid, banned: true })
  })).status, 200);
  await Promise.all(waits.splice(0));
  assert.deepEqual(kickedUids, [uid, uid]);
});
