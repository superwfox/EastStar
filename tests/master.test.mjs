import { DatabaseSync } from 'node:sqlite';
import { readdirSync, readFileSync } from 'node:fs';
import assert from 'node:assert/strict';
import test from 'node:test';
import { createMaster } from '../src/master.mjs';
import { validateRegistry } from '../src/registry.mjs';
import { hash, hex, now, sign } from '../src/runtime.mjs';
import { scheduleServerProbes } from '../src/server-probes.mjs';

function isolatedDatabase({ before } = {}) {
  const sqlite = new DatabaseSync(':memory:');
  const migrations = new URL('../migrations/', import.meta.url);
  for (const file of readdirSync(migrations).filter(file => file.endsWith('.sql')).sort()) {
    if (before && file >= before) break;
    sqlite.exec(readFileSync(new URL(file, migrations), 'utf8'));
  }
  class Statement {
    constructor(sql, params = []) { this.sql = sql; this.params = params; }
    bind(...params) { return new Statement(this.sql, params.map(value => value instanceof ArrayBuffer ? new Uint8Array(value) : value)); }
    all() { return { results: sqlite.prepare(this.sql).all(...this.params) }; }
    first() { return sqlite.prepare(this.sql).get(...this.params) ?? null; }
    run() { return { meta: sqlite.prepare(this.sql).run(...this.params), results: [] }; }
  }
  return { sqlite, prepare: sql => new Statement(sql), async batch(statements) {
    sqlite.exec('BEGIN');
    try {
      const result = statements.map(statement => /^\s*(SELECT|WITH)\b/i.test(statement.sql) ? statement.all() : statement.run());
      sqlite.exec('COMMIT');
      return result;
    } catch (error) {
      sqlite.exec('ROLLBACK');
      throw error;
    }
  } };
}

test('scheduled probes require authorization and take a server offline after three missed rounds', async t => {
  const initialSlot = Date.UTC(2026, 11, 1, 8);
  const interval = 300000;
  t.mock.timers.enable({ apis: ['Date'], now: initialSlot });
  const db = isolatedDatabase();
  t.after(() => db.sqlite.close());
  const id = '1'.repeat(32);
  const boot = '2'.repeat(32);
  const key = 'a'.repeat(64);
  const token = 'b'.repeat(64);
  const env = { DB: db, SERVER_KEYS: JSON.stringify({ [id]: key }), EASTSTAR_PROBE_TOKEN: token,
    EASTSTAR_SITE_ORIGIN: 'https://eaststar.example', EASTSTAR_REVIEWER_GITHUB_IDS: '42' };
  const catalog = validateRegistry([{ id, owner: 'maintainer', host: '1.1.1.1', port: 37015 }]);
  const handle = createMaster(catalog, '');
  const request = (path, options) => handle(new Request('https://eaststar.example' + path, options), env, {});
  const runner = { Authorization: 'Bearer ' + token };
  const server = { Authorization: 'Bearer ' + key, 'X-EastStar-Server': id, 'X-EastStar-Boot': boot };
  const jobs = () => request('/server/status-probe/jobs', { method: 'POST', headers: runner }).then(r => r.json());
  const state = () => request('/api/site/servers').then(r => r.json()).then(r => r.servers[0]);
  const gameList = () => request('/client/servers').then(r => r.json()).then(servers => servers.map(server => server.id));
  const playerToken = 'c'.repeat(32);
  const join = (stage) => request('/client/auth_with_server?' + new URLSearchParams({
    id: '99', playerToken, server: id, stage
  }), { method: 'POST' });
  db.sqlite.prepare('INSERT INTO players (uid, username, token_hash, token_expires) VALUES (?, ?, ?, ?)').run('99', 'Test player', await hash(playerToken), now() + 4 * 86400);

  db.sqlite.prepare(`INSERT INTO server_runs
    (server_id, boot_id, generation, address, port, name, description, map, playlist, max_players, password_hash, mods, started_at)
    VALUES (?, ?, 1, '1.1.1.1', 37015, 'Test server', '', '', '', 8, '', '{"Mods":[]}', ?)`).run(id, boot, now());
  assert.equal((await request('/server/status-probe/jobs', { method: 'POST' })).status, 403);
  assert.deepEqual(await jobs(), { jobs: [] });
  const unprobed = await state();
  assert.equal(unprobed.reachability, 'unknown');
  assert.equal(unprobed.online, true);
  assert.deepEqual(await gameList(), [id]);
  assert.equal((await join('check')).status, 200);
  assert.equal(Object.hasOwn(unprobed, 'host'), false);
  assert.equal(Object.hasOwn(unprobed, 'port'), false);
  const sessions = db.sqlite.prepare('INSERT INTO site_sessions VALUES (?, ?, ?, ?)');
  const reviewer = 'd'.repeat(64);
  const viewer = 'e'.repeat(64);
  sessions.run(await hash(reviewer), '42', 'reviewer', now() + 60);
  sessions.run(await hash(viewer), '43', 'viewer', now() + 60);
  const signedInList = account => request('/api/site/servers', { headers: { Cookie: `__Host-eaststar_web=${account}` } });
  const viewerList = await signedInList(viewer).then(r => r.json());
  assert.deepEqual(viewerList, { servers: [unprobed], canViewAddresses: false });
  const privateResponse = await signedInList(reviewer);
  assert.equal(privateResponse.headers.get('Cache-Control'), 'no-store');
  assert.deepEqual(await privateResponse.json(), {
    servers: [{ ...unprobed, host: '1.1.1.1', port: 37015 }], canViewAddresses: true
  });
  await scheduleServerProbes({ scheduledTime: initialSlot }, env);
  const { jobs: scheduled } = await jobs();
  assert.equal(scheduled.length, 1);
  const [{ payload, signature, challenge }] = scheduled;
  assert.equal(JSON.parse(payload).type, 'status_probe');
  assert.deepEqual(await jobs(), { jobs: [] });
  const bootKey = hex(await sign(key, 'boot:' + boot)).slice(0, 32);
  assert.equal(signature, hex(await sign(bootKey, payload)));
  const sent = await request('/server/status-probe/sent', { method: 'POST', headers: runner, body: JSON.stringify({ challenges: [challenge] }) });
  assert.equal(sent.status, 200);
  assert.equal((await state()).reachability, 'unknown');
  const confirmed = await request('/server/status-probe/confirm?challenge=' + challenge, { method: 'POST', headers: server });
  assert.equal(confirmed.status, 200);
  const reachable = await state();
  assert.equal(reachable.reachability, 'reachable');
  assert.ok(reachable.lastProbedAt && reachable.lastReachableAt);
  assert.equal(reachable.challenge, undefined);

  for (let round = 1; round <= 3; round++) {
    const slot = initialSlot + round * interval;
    t.mock.timers.setTime(slot);
    await scheduleServerProbes({ scheduledTime: slot }, env);
    await scheduleServerProbes({ scheduledTime: slot }, env);
    if (round < 3) {
      const { jobs: expected } = await jobs();
      assert.equal(expected.length, 1);
      assert.equal((await jobs()).jobs.length, 0);
      if (round === 1) {
        await request('/server/status-probe/sent', { method: 'POST', headers: runner,
          body: JSON.stringify({ challenges: [expected[0].challenge] }) });
      }
    }
    assert.equal((await state()).online, true);
    t.mock.timers.setTime(slot + 120000);
    assert.equal((await state()).online, round < 3);
    assert.deepEqual(await gameList(), round < 3 ? [id] : []);
  }
  const unreachable = await state();
  assert.equal(unreachable.reachability, 'no_response');
  assert.equal(unreachable.online, false);
  for (const stage of ['check', '']) {
    const response = await join(stage);
    assert.equal(response.status, 404);
    assert.equal((await response.json()).error.enum, 'GAMESERVER_NOT_FOUND');
  }
  assert.equal(db.sqlite.prepare('SELECT COUNT(*) AS count FROM joins').get().count, 0);

  const later = initialSlot + 3 * 86400000;
  t.mock.timers.setTime(later);
  await scheduleServerProbes({ scheduledTime: later }, env);
  const stale = await state();
  assert.equal(stale.reachability, 'stale');
  assert.equal(stale.online, false);
  const [recovery] = (await jobs()).jobs;
  assert.equal((await request('/server/status-probe/confirm?challenge=' + recovery.challenge,
    { method: 'POST', headers: server })).status, 200);
  assert.equal((await state()).online, true);
  assert.deepEqual(await gameList(), [id]);
  assert.equal((await join('')).status, 200);
  assert.equal((await request('/server/remove_server', { method: 'DELETE', headers: server })).status, 200);
  assert.equal((await state()).online, false);
  assert.equal((await state()).runtime, 'stopped');
  assert.deepEqual(await gameList(), []);
  assert.equal((await join('check')).status, 404);
});

test('startup UDP probes run outside the scheduled window and distinguish missing dispatch from missing replies', async t => {
  const clock = Date.UTC(2026, 11, 1, 8, 2);
  t.mock.timers.enable({ apis: ['Date'], now: clock });
  const db = isolatedDatabase();
  t.after(() => db.sqlite.close());
  const id = '1'.repeat(32);
  const key = 'a'.repeat(64);
  const token = 'b'.repeat(64);
  const catalog = validateRegistry([{ id, owner: 'maintainer', host: '1.1.1.1', port: 37015 }]);
  const env = { DB: db, SERVER_KEYS: JSON.stringify({ [id]: key }), EASTSTAR_PROBE_TOKEN: token };
  const handle = createMaster(catalog, '');
  const request = (route, options) => handle(new Request('https://eaststar.example' + route, options), env, {});
  const route = '/server/status-probe/';
  const runner = { Authorization: 'Bearer ' + token };
  let boot = '2'.repeat(32);
  const server = () => ({ Authorization: 'Bearer ' + key, 'X-EastStar-Server': id, 'X-EastStar-Boot': boot });
  const startup = (method = 'GET') => request(route + 'startup', { method, headers: server() }).then(r => r.json());
  const jobs = () => request(route + 'jobs', { method: 'POST', headers: runner }).then(r => r.json()).then(r => r.jobs);
  const sent = challenge => request(route + 'sent', { method: 'POST', headers: runner, body: JSON.stringify({ challenges: [challenge] }) });
  const confirm = challenge => request(route + 'confirm?challenge=' + challenge, { method: 'POST', headers: server() });

  db.sqlite.prepare(`INSERT INTO server_runs
    (server_id, boot_id, generation, address, port, name, description, map, playlist, max_players, password_hash, mods, started_at)
    VALUES (?, ?, 1, '1.1.1.1', 37015, 'Test server', '', '', '', 8, '', '{"Mods":[]}', ?)`).run(id, boot, now());
  assert.equal((await request(route + 'startup', { method: 'POST' })).status, 403);
  assert.deepEqual(await startup('POST'), { state: 'pending' });
  assert.deepEqual(await startup('POST'), { state: 'pending' });
  const [first] = await jobs();
  assert.equal(first.port, 37015);
  assert.equal(first.signature, hex(await sign(hex(await sign(key, 'boot:' + boot)).slice(0, 32), first.payload)));
  assert.deepEqual(await jobs(), []);
  assert.equal((await confirm(first.challenge)).status, 200);
  assert.deepEqual(await startup(), { state: 'reachable' });
  assert.deepEqual(await startup('POST'), { state: 'reachable' });

  boot = '3'.repeat(32);
  db.sqlite.prepare('UPDATE server_runs SET boot_id = ? WHERE server_id = ?').run(boot, id);
  assert.deepEqual(await startup('POST'), { state: 'pending' });
  const [second] = await jobs();
  assert.notEqual(second.challenge, first.challenge);
  assert.equal((await confirm(first.challenge)).status, 404);
  assert.equal((await sent(second.challenge)).status, 200);
  t.mock.timers.setTime(clock + 25000);
  assert.deepEqual(await startup(), { state: 'no_response' });
  assert.deepEqual(await startup('POST'), { state: 'no_response' });

  boot = '4'.repeat(32);
  db.sqlite.prepare('UPDATE server_runs SET boot_id = ? WHERE server_id = ?').run(boot, id);
  assert.deepEqual(await startup('POST'), { state: 'pending' });
  t.mock.timers.setTime(clock + 56000);
  assert.deepEqual(await startup(), { state: 'unavailable' });
  assert.deepEqual(await jobs(), []);
  assert.equal(db.sqlite.prepare('SELECT COUNT(*) AS count FROM server_status_probes').get().count, 0);
  assert.deepEqual((await request('/client/servers').then(r => r.json())).map(server => server.id), [id]);
});

test('anti-cheat seals authenticated bans and does not replay them after manual unban', async t => {
  const db = isolatedDatabase();
  t.after(() => db.sqlite.close());
  const id = 'a'.repeat(32);
  const other = 'b'.repeat(32);
  const boot = 'c'.repeat(32);
  const key = 'd'.repeat(64);
  const target = '18446744073709551612';
  const reporter = '11';
  const otherTarget = '12';
  const clock = now();
  const token = '9'.repeat(32);
  const tokenHash = await hash(token);
  const catalog = validateRegistry([
    { id, owner: 'maintainer', host: '1.1.1.1', port: 37015 },
    { id: other, owner: 'maintainer', host: '1.0.0.1', port: 37016 }
  ]);
  const handle = createMaster(catalog, '');
  const env = { DB: db, SERVER_KEYS: JSON.stringify({ [id]: key, [other]: key }) };
  const req = (path, options) => handle(new Request('https://eaststar.example' + path, options), env, {});
  const server = { Authorization: 'Bearer ' + key, 'X-EastStar-Server': id, 'X-EastStar-Boot': boot };
  const insertPlayer = db.sqlite.prepare('INSERT INTO players VALUES (?, ?, ?, ?)');
  const insertJoin = db.sqlite.prepare(`INSERT INTO joins (ticket, uid, server_id, boot_id, state, expires)
    VALUES (?, ?, ?, ?, 'active', 0)`);
  const insertRun = db.sqlite.prepare(`INSERT INTO server_runs
    (server_id, boot_id, generation, address, port, name, description, map, playlist, max_players, password_hash, mods, started_at)
    VALUES (?, ?, 1, ?, ?, 'Fixture server', '', 'mp_angel_city', '', 8, '', '{"Mods":[]}', ?)`);
  insertRun.run(id, boot, '1.1.1.1', 37015, clock);
  insertRun.run(other, boot, '1.0.0.1', 37016, clock);
  for (const [uid, name, ticket, host] of [[target, 'Pilot', '1', id], [reporter, 'Witness', '2', id],
    [otherTarget, 'Other pilot', '3', other]]) {
    insertPlayer.run(uid, name, tokenHash, clock + 60);
    insertJoin.run(ticket.repeat(31), uid, host, boot);
  }
  const samples = Array.from({ length: 5 }, (_, i) => ({
    victim: reporter, weapon: 'mp_weapon_car', at: 3000 * i, error: 36, turn: 0, tracked: 0
  }));
  const body = { target, match: '1'.repeat(32), kind: 'silent', warnedAt: String(clock), report: '', evidence: samples };
  const ban = (payload, headers = server) => req('/server/anticheat/ban', { method: 'POST', headers, body: JSON.stringify(payload) });
  assert.equal((await ban(body, {})).status, 403);
  assert.equal((await ban({ ...body, target: otherTarget })).status, 409);
  assert.equal((await ban({ ...body, evidence: samples.slice(0, 4) })).status, 400);
  assert.equal((await ban({ ...body, evidence: [samples[0]], report: '99' })).status, 409);
  assert.equal((await ban(body)).status, 200);
  assert.equal((await ban(body)).status, 200);
  assert.equal(db.sqlite.prepare('SELECT COUNT(*) AS n FROM anticheat_bans').get().n, 1);
  assert.equal(db.sqlite.prepare('SELECT revision FROM report_snapshot_state WHERE id = 1').get().revision, 1);
  const join = await req('/client/auth_with_server?' + new URLSearchParams({ id: target, playerToken: token, server: other }), { method: 'POST' });
  assert.equal(join.status, 403);

  db.sqlite.prepare('DELETE FROM player_bans WHERE uid = ?').run(target);
  assert.equal((await ban(body)).status, 409);
  const report = await req('/server/reports', { method: 'POST', headers: server,
    body: JSON.stringify({ reporter, target, reason: 'Unexpected aim during the match' }) });
  assert.equal(report.status, 201);
  const reportId = String((await report.json()).id);
  assert.equal((await ban({ ...body, match: '2'.repeat(32), report: reportId, evidence: [samples[0]] })).status, 200);
  db.sqlite.prepare('DELETE FROM player_bans WHERE uid = ?').run(target);
  assert.equal((await ban({ ...body, match: '3'.repeat(32), report: reportId, evidence: [samples[0]] })).status, 409);
});

test('registration, real join states and cross-server save fencing', async t => {
  const db = isolatedDatabase();
  t.after(() => db.sqlite.close());
  const uid = '18446744073709551612';
  const playerToken = 'a'.repeat(32);
  const owner = 'maintainer';
  const A = '1'.repeat(32);
  const B = '2'.repeat(32);
  const registry = validateRegistry([{ id: A, owner, host: '1.1.1.1', port: 37015 }, { id: B, owner, host: '1.0.0.1', port: 37016 }]);
  const fixture = readFileSync(new URL('../src/upstream/default-pdata.base64', import.meta.url), 'utf8');
  const handle = createMaster(registry, fixture);
  const key = '9'.repeat(64);
  const env = { DB: db, SERVER_KEYS: JSON.stringify({ [A]: key, [B]: key }) };
  const tokenHash = Buffer.from(await crypto.subtle.digest('SHA-256', new TextEncoder().encode(playerToken))).toString('hex');
  db.sqlite.prepare('INSERT INTO players VALUES (?, ?, ?, ?)').run(uid, 'Pilot', tokenHash, 4000000000);
  const req = (path, options) => handle(new Request('https://eaststar.example' + path, options), env);
  const serverHeaders = (id, boot) => ({ Authorization: `Bearer ${key}`, 'X-EastStar-Server': id, 'X-EastStar-Boot': boot });
  const bootA = 'b'.repeat(32);
  const bootB = 'c'.repeat(32);
  async function register(id, boot, port) {
    const boundary = 'EastStarRegistrationAbC';
    const body = `--${boundary}\r\nContent-Disposition: form-data; name="modinfo"; filename="modinfo.json"\r\n` +
      `Content-Type: application/json\r\n\r\n{"Mods":[]}\r\n--${boundary}--\r\n`;
    return req(`/server/add_server?port=${port}&maxPlayers=12&name=Trial&map=mp_angel_city&playlist=aitdm`,
      { method: 'POST', headers: { ...serverHeaders(id, boot), 'Content-Type': `multipart/form-data; boundary=${boundary}` }, body });
  }
  assert.equal((await register(A, bootA, 37015)).status, 200);
  assert.equal((await register(B, bootB, 37016)).status, 200);
  assert.equal((await req('/client/servers').then(r => r.json())).length, 2);
  const titlePath = `/client/title?id=${uid}`;
  const playerHeaders = { Authorization: `Bearer ${playerToken}`, 'Content-Type': 'application/json' };
  const setTitle = title => req(titlePath, { method: 'POST', headers: playerHeaders, body: JSON.stringify({ title }) });
  assert.equal((await req(titlePath)).status, 401);
  assert.deepEqual(await req(titlePath, { headers: playerHeaders }).then(r => r.json()), { title: '' });
  assert.equal((await setTitle('天际守护者甲')).status, 400);
  assert.equal((await setTitle('A\nB')).status, 400);
  assert.deepEqual(await setTitle('  天际守护者  ').then(r => r.json()), { title: '天际守护者' });
  const localPlayer = await req(`/client/auth_with_self?id=${uid}&playerToken=${playerToken}`, { method: 'POST' }).then(r => r.json());
  assert.equal(localPlayer.id, uid);
  assert.equal(localPlayer.title, '天际守护者');

  const join = (id, password = '') => req('/client/auth_with_server?' +
    new URLSearchParams({ id: uid, playerToken, server: id, password }), { method: 'POST' });
  const setPassword = (password, boot = bootA) => req('/server/password', {
    method: 'POST', headers: serverHeaders(A, boot), body: JSON.stringify({ password })
  });
  assert.equal((await setPassword('测试密码')).status, 200);
  assert.equal((await join(A)).status, 403);
  assert.equal((await req('/client/servers').then(r => r.json())).find(server => server.id === A).hasPassword, true);
  const firstJoin = await join(A, '测试密码').then(r => r.json());
  const token = firstJoin.authToken;
  assert.equal(JSON.parse(firstJoin.prepare.payload).title, '天际守护者');
  assert.deepEqual(await setTitle('').then(r => r.json()), { title: '' });
  assert.equal(token.length, 31);
  assert.equal((await setPassword('')).status, 200);
  assert.equal((await req('/client/servers').then(r => r.json())).find(server => server.id === A).hasPassword, false);
  assert.equal((await req(`/server/connect?token=${token}`, { headers: serverHeaders(B, bootB) })).status, 409);
  const data = new Uint8Array(await req(`/server/connect?token=${token}`, { headers: serverHeaders(A, bootA) }).then(r => r.arrayBuffer()));
  assert.equal(data.length, 56306);
  assert.equal((await req(`/server/connect?token=${token}&reject=`, { method: 'POST', headers: serverHeaders(A, bootA) })).status, 200);
  assert.equal((await req(`/server/activate?token=${token}`, { method: 'POST', headers: serverHeaders(A, bootA) })).status, 200);
  assert.equal((await join(B)).status, 409);

  const updated = data.slice();
  updated[updated.length - 1] ^= 1;
  const save = (sequence, value) => {
    const form = new FormData();
    form.set('pdata', new Blob([value]), 'player.pdata');
    return req(`/accounts/write_persistence?id=${uid}&serverId=${A}&session=${token}&seq=${sequence}&final=1`,
      { method: 'POST', headers: serverHeaders(A, bootA), body: form });
  };
  assert.equal((await save(2, updated)).status, 200);
  assert.equal((await save(2, updated)).status, 200);
  assert.equal((await save(2, data)).status, 409);
  assert.equal((await save(1, data)).status, 409);
  const other = (await join(B).then(r => r.json())).authToken;
  const loaded = new Uint8Array(await req(`/server/connect?token=${other}`, { headers: serverHeaders(B, bootB) }).then(r => r.arrayBuffer()));
  assert.deepEqual(loaded, updated);
  assert.equal((await req(`/server/connect?token=${other}&reject=`, { method: 'POST', headers: serverHeaders(B, bootB) })).status, 200);
  assert.equal((await req(`/server/activate?token=${other}`, { method: 'POST', headers: serverHeaders(B, bootB) })).status, 200);

  const clientSave = (tokenHeader, value, targetUid = uid) => {
    const form = new FormData();
    form.set('pdata', new Blob([value]), 'file.pdata');
    return req(`/client/write_persistence?id=${targetUid}`, {
      method: 'POST',
      headers: tokenHeader ? { Authorization: `Bearer ${tokenHeader}` } : {},
      body: form
    });
  };
  const inboxUpdated = updated.slice();
  inboxUpdated[inboxUpdated.length - 1] ^= 2;
  assert.equal((await clientSave('', inboxUpdated)).status, 401);
  assert.equal((await clientSave('deadbeef'.repeat(4), inboxUpdated)).status, 401);
  assert.equal((await clientSave(playerToken, inboxUpdated)).status, 409);

  const finalizeB = new FormData();
  finalizeB.set('pdata', new Blob([updated]), 'player.pdata');
  assert.equal((await req(`/accounts/write_persistence?id=${uid}&serverId=${B}&session=${other}&seq=1&final=1`,
    { method: 'POST', headers: serverHeaders(B, bootB), body: finalizeB })).status, 200);

  assert.equal((await clientSave(playerToken, new Uint8Array(100))).status, 400);
  assert.equal((await clientSave(playerToken, inboxUpdated)).status, 200);

  const selfAuth = await req(`/client/auth_with_self?id=${uid}&playerToken=${playerToken}`, { method: 'POST' }).then(r => r.json());
  assert.deepEqual(Uint8Array.from(selfAuth.persistentData), inboxUpdated);

  const third = (await join(B).then(r => r.json())).authToken;
  const reloaded = new Uint8Array(await req(`/server/connect?token=${third}`, { headers: serverHeaders(B, bootB) }).then(r => r.arrayBuffer()));
  assert.deepEqual(reloaded, inboxUpdated);

  assert.equal((await req('/server/remove_server', { method: 'DELETE', headers: serverHeaders(A, bootA) })).status, 200);
  assert.equal((await register(A, bootA, 37015)).status, 409);
  assert.equal((await register(A, 'd'.repeat(32), 37015)).status, 200);
  assert.equal((await register(A, bootA, 37015)).status, 409);
  assert.equal((await setPassword('stale boot')).status, 409);
});

test('registry rejects duplicate endpoints and private IPv4 addresses', () => {
  const entry = { id: 'a'.repeat(32), owner: 'owner', host: 'games.example.org', port: 37015 };
  assert.throws(() => validateRegistry([entry, { ...entry, id: 'b'.repeat(32) }]));
  assert.throws(() => validateRegistry([{ ...entry, host: '127.0.0.1' }]));
  assert.throws(() => validateRegistry([{ ...entry, port: 65536 }]));
});

test('GitHub OAuth exchanges a bearer token, establishes a session and reports rejected credentials', async t => {
  const db = isolatedDatabase();
  t.after(() => db.sqlite.close());
  const origin = 'https://eaststar.example';
  const env = {
    DB: db, EASTSTAR_SITE_ORIGIN: origin, EASTSTAR_REVIEWER_GITHUB_IDS: '42',
    GITHUB_OAUTH_CLIENT_ID: ' example-client ', GITHUB_OAUTH_CLIENT_SECRET: ' example-secret '
  };
  const handle = createMaster([], '');
  const request = (path, options) => handle(new Request(origin + path, options), env);
  const cookie = (response, name) => response.headers.getSetCookie().find(value => value.startsWith(`${name}=`))?.split(';')[0];
  const token = 'example.payload.signature';
  let challenge;

  t.mock.method(globalThis, 'fetch', async (url, options) => {
    if (url === 'https://github.com/login/oauth/access_token') {
      const body = new URLSearchParams(options.body);
      assert.equal(options.headers['Content-Type'], 'application/x-www-form-urlencoded');
      assert.equal(body.get('client_id'), 'example-client');
      assert.equal(body.get('client_secret'), 'example-secret');
      assert.equal(body.get('redirect_uri'), `${origin}/api/site/auth/callback`);
      const digest = await crypto.subtle.digest('SHA-256', new TextEncoder().encode(body.get('code_verifier')));
      assert.equal(Buffer.from(digest).toString('base64url'), challenge);
      const code = body.get('code');
      if (code === 'test-rejected') return Response.json({ error: 'incorrect_client_credentials' });
      return Response.json({ access_token: code === 'test-accepted' ? token : `${token}.${code}` });
    }
    assert.equal(options.headers['X-GitHub-Api-Version'], '2026-03-10');
    if (url.endsWith('/applications/example-client/token')) {
      assert.equal(options.method, 'POST');
      assert.equal(options.headers.Authorization, `Basic ${btoa('example-client:example-secret')}`);
      const checkedToken = JSON.parse(options.body).access_token;
      if (checkedToken === `${token}.test-fallback`) {
        return Response.json({ app: { client_id: 'example-client' }, user: { id: '42', login: 'pilot' } });
      }
      assert.equal(checkedToken, `${token}.test-profile-failed`);
      return Response.json({}, { status: 404 });
    }
    assert.equal(url, 'https://api.github.com/user');
    if (options.headers.Authorization.startsWith(`Bearer ${token}.`)) return Response.json({}, { status: 403 });
    assert.equal(options.headers.Authorization, `Bearer ${token}`);
    return Response.json({ id: 42, login: 'pilot' });
  });

  async function callback(code) {
    const start = await request('/api/site/auth/github');
    const authorize = new URL(start.headers.get('location'));
    assert.equal(authorize.searchParams.get('client_id'), 'example-client');
    challenge = authorize.searchParams.get('code_challenge');
    const params = new URLSearchParams({ state: authorize.searchParams.get('state'), code });
    return request(`/api/site/auth/callback?${params}`, { headers: { Cookie: cookie(start, '__Host-eaststar_oauth') } });
  }

  const loggedIn = await callback('test-accepted');
  assert.equal(loggedIn.headers.get('location'), '/#host');
  const session = await request('/api/site/session', { headers: { Cookie: cookie(loggedIn, '__Host-eaststar_web') } });
  const expectedSession = { user: { login: 'pilot', canReview: true }, loginAvailable: true, serverNameMaxBytes: 63 };
  assert.deepEqual(await session.json(), expectedSession);
  const rejected = await callback('test-rejected');
  assert.equal(rejected.headers.get('location'), '/?login=oauth_credentials#host');
  assert.equal(cookie(rejected, '__Host-eaststar_web'), undefined);

  const fallback = await callback('test-fallback');
  assert.equal(fallback.headers.get('location'), '/#host');
  const fallbackSession = await request('/api/site/session', { headers: { Cookie: cookie(fallback, '__Host-eaststar_web') } });
  assert.deepEqual(await fallbackSession.json(), expectedSession);

  const profileFailed = await callback('test-profile-failed');
  assert.equal(profileFailed.headers.get('location'), '/?login=oauth_profile&github_status=403%2F404#host');
  assert.equal(cookie(profileFailed, '__Host-eaststar_web'), undefined);
});

test('registry issues close after review or permanent application withdrawal', async t => {
  const db = isolatedDatabase({ before: '0003' });
  t.after(() => db.sqlite.close());
  const origin = 'https://eaststar.example';
  const env = {
    DB: db, EASTSTAR_SITE_ORIGIN: origin, EASTSTAR_REVIEWER_GITHUB_IDS: '42',
    EASTSTAR_SITE_SERVER_KEY: 'a'.repeat(64), EASTSTAR_REGISTRY_ISSUES_TOKEN: 'test-token'
  };
  const applicant = '1'.repeat(64);
  const reviewer = '2'.repeat(64);
  const other = '3'.repeat(64);
  const session = db.sqlite.prepare('INSERT INTO site_sessions VALUES (?, ?, ?, ?)');
  session.run(await hash(applicant), '10', 'private-applicant', now() + 3600);
  session.run(await hash(reviewer), '42', 'reviewer', now() + 3600);
  session.run(await hash(other), '11', 'other', now() + 3600);

  const handle = createMaster([], '');
  const waits = [];
  const ctx = { waitUntil: (promise) => waits.push(promise) };
  const request = (path, token, method = 'GET', data, context = ctx) => handle(new Request(`${origin}/api/site/${path}`, {
    method,
    headers: { Origin: origin, Cookie: `__Host-eaststar_web=${token}`, 'Content-Type': 'application/json' },
    body: JSON.stringify(data)
  }), env, context);
  const flush = () => Promise.all(waits.splice(0));
  const details = {
    type: 'formal', host: 'server.example.com', port: 37015, name: 'Private server name',
    description: 'Private description', qq: '123456'
  };
  assert.equal((await request('applications', applicant, 'POST', { ...details, port: 37014 }, null)).status, 201);
  db.sqlite.exec(readFileSync(new URL('../migrations/0003_registry_issues.sql', import.meta.url), 'utf8'));
  assert.equal((await request('applications', applicant, 'POST', { ...details, port: 37013 }, null)).status, 201);
  db.sqlite.exec("UPDATE server_applications SET status = 'withdrawn' WHERE port = 37013");
  db.sqlite.exec(readFileSync(new URL('../migrations/0004_delete_withdrawn_applications.sql', import.meta.url), 'utf8'));
  assert.equal(db.sqlite.prepare('SELECT count(*) AS count FROM registry_issue_notifications').get().count, 0);
  assert.equal(db.sqlite.prepare('SELECT count(*) AS count FROM server_applications WHERE port = 37013').get().count, 0);

  const requests = [];
  const issues = [];
  const log = t.mock.method(console, 'error', () => {});
  const issuesApi = 'https://api.github.com/repos/superwfox/EastStar-Registry/issues';
  t.mock.method(globalThis, 'fetch', async (url, options) => {
    requests.push({ url, method: options.method, redirect: options.redirect, authorization: options.headers.Authorization, body: options.body });
    if (options.method === 'POST') {
      const issue = { number: 24 + issues.length, ...JSON.parse(options.body) };
      issues.push(issue);
      if (issue.number === 24) throw new Error('GitHub accepted the issue but its response was lost');
      return Response.json(issue, { status: 201 });
    }
    if (options.method === 'GET') return Response.json(issues);
    return Response.json({ ...issues[0], state: 'closed' });
  });

  const submitted = await request('applications', applicant, 'POST', details);
  assert.equal(submitted.status, 201);
  const { application } = await submitted.json();
  await flush();
  assert.equal(log.mock.callCount(), 1);
  assert.deepEqual(requests[0], {
    url: issuesApi, method: 'POST', redirect: 'manual', authorization: 'Bearer test-token',
    body: JSON.stringify({
      title: `新开服申请 ${application.id}`,
      body: `申请编号：${application.id}\n\n[在官网登录并查看审核队列](${origin}/#host)`,
      assignees: ['superwfox']
    })
  });
  assert.deepEqual(await request('applications', other).then(response => response.json()), { applications: [] });
  assert.equal((await request('review', other)).status, 403);

  const approved = await request(`review/${application.id}`, reviewer, 'POST', { status: 'approved', revision: 1 });
  assert.equal(approved.status, 200);
  await flush();
  assert.equal(issues.length, 1);
  assert.equal(requests.length, 3);
  assert.equal(requests[1].method, 'GET');
  assert.ok(requests[1].url.startsWith(`${issuesApi}?`));
  assert.deepEqual(requests[2], {
    url: `${issuesApi}/24`, method: 'PATCH', redirect: 'manual', authorization: 'Bearer test-token', body: '{"state":"closed"}'
  });
  assert.equal((await request('applications', applicant).then(response => response.json())).applications
    .find(row => row.id === application.id).status, 'approved');
  assert.equal((await request('review', reviewer)).status, 200);
  await flush();
  assert.equal(requests.length, 3);

  const edit = name => request(`applications/${application.id}`, applicant, 'PATCH', { ...details, name, revision: 2 });
  const maximum = '泰'.repeat(21);
  assert.equal((await edit(maximum + 'a')).status, 400);
  const edited = await edit(maximum);
  assert.equal(edited.status, 200);
  assert.equal((await edited.json()).application.name, maximum);

  const withdrawable = await request('applications', applicant, 'POST', { ...details, port: 37012 });
  assert.equal(withdrawable.status, 201);
  const { application: pending } = await withdrawable.json();
  await flush();
  assert.equal((await request(`applications/${pending.id}/withdraw`, other, 'POST', { revision: 1 })).status, 409);
  assert.equal((await request(`applications/${pending.id}/withdraw`, applicant, 'POST', { revision: 1 })).status, 200);
  await flush();
  assert.equal(db.sqlite.prepare('SELECT id FROM server_applications WHERE id = ?').get(pending.id), undefined);
  assert.equal(db.sqlite.prepare('SELECT application_id FROM registry_issue_notifications WHERE application_id = ?').get(pending.id), undefined);
  assert.equal(requests.at(-1).url, `${issuesApi}/25`);
  assert.equal(requests.at(-1).body, '{"state":"closed"}');
});
