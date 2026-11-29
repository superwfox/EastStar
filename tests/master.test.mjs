import { DatabaseSync } from 'node:sqlite';
import { readFileSync } from 'node:fs';
import assert from 'node:assert/strict';
import test from 'node:test';
import { createMaster } from '../src/master.mjs';
import { validateRegistry } from '../src/registry.mjs';

function isolatedDatabase() {
  const sqlite = new DatabaseSync(':memory:');
  sqlite.exec(readFileSync(new URL('../migrations/0001_initial.sql', import.meta.url), 'utf8'));
  sqlite.exec(readFileSync(new URL('../migrations/0002_website.sql', import.meta.url), 'utf8'));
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
      const result = statements.map(statement => /^\s*SELECT\b/i.test(statement.sql) ? statement.all() : statement.run());
      sqlite.exec('COMMIT');
      return result;
    } catch (error) {
      sqlite.exec('ROLLBACK');
      throw error;
    }
  } };
}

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
  assert.equal((await req(`/client/auth_with_self?id=${uid}&playerToken=${playerToken}`, { method: 'POST' }).then(r => r.json())).id, uid);

  const join = id => req(`/client/auth_with_server?id=${uid}&playerToken=${playerToken}&server=${id}`, { method: 'POST' });
  const token = (await join(A).then(r => r.json())).authToken;
  assert.equal(token.length, 31);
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
});

test('registry rejects duplicate endpoints and private IPv4 addresses', () => {
  const entry = { id: 'a'.repeat(32), owner: 'owner', host: 'games.example.org', port: 37015 };
  assert.throws(() => validateRegistry([entry, { ...entry, id: 'b'.repeat(32) }]));
  assert.throws(() => validateRegistry([{ ...entry, host: '127.0.0.1' }]));
  assert.throws(() => validateRegistry([{ ...entry, port: 65536 }]));
});
