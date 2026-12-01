import assert from 'node:assert/strict';
import test from 'node:test';
import { withRequestLimits } from '../src/request-limits.mjs';

function limiter(max, keys = []) {
  const counts = new Map();
  return { limit({ key }) {
    keys.push(key);
    const count = (counts.get(key) ?? 0) + 1;
    counts.set(key, count);
    return { success: count <= max };
  } };
}

function request(path, ip, headers = {}) {
  return new Request('https://eaststar.example' + path, {
    headers: { ...(ip ? { 'CF-Connecting-IP': ip } : {}), ...headers }
  });
}

test('the API limiter counts a source before looking at claimed identity or credentials', async () => {
  const keys = [];
  const key = 'a'.repeat(64);
  const env = { EASTSTAR_API_IP_LIMIT: limiter(1, keys), EASTSTAR_RATE_LIMIT_BYPASS_KEY: key };
  let forwarded = 0;
  const fetch = withRequestLimits(() => {
    forwarded++;
    return new Response(null, { status: 403 });
  });

  assert.equal((await fetch(request('/server/connect?token=1', '192.0.2.1', { Authorization: 'Bearer bad-one' }), env)).status, 403);
  const rejection = await fetch(request('/accounts/write_persistence?id=2', '192.0.2.1', {
    Authorization: 'Bearer bad-two', 'X-EastStar-Server': 'fake', 'X-Forwarded-For': '198.51.100.1',
    'CF-Connecting-IPv6': '2001:db8::1',
    'X-EastStar-Rate-Limit-Key': 'b'.repeat(64)
  }), env);
  assert.equal(rejection.status, 429);
  assert.equal(rejection.headers.get('Cache-Control'), 'no-store');
  assert.equal(rejection.headers.get('Retry-After'), '60');
  assert.equal((await rejection.json()).error.enum, 'RATE_LIMITED');
  assert.equal(forwarded, 1);

  assert.equal((await fetch(request('/server/connect', '192.0.2.1', { 'X-EastStar-Rate-Limit-Key': key }), env)).status, 403);
  assert.equal(forwarded, 2);
  assert.deepEqual(keys, ['v4:192.0.2.1', 'v4:192.0.2.1']);
});

test('IPv6 address rotation stays in the same source bucket, while login and public limits are separate', async () => {
  const keys = [];
  const env = {
    EASTSTAR_API_IP_LIMIT: limiter(10, keys),
    EASTSTAR_LOGIN_IP_LIMIT: limiter(1),
    EASTSTAR_LOGIN_SERVICE_LIMIT: limiter(10),
    EASTSTAR_PUBLIC_IP_LIMIT: limiter(1)
  };
  const fetch = withRequestLimits(() => new Response(null, { status: 204 }));
  assert.equal((await fetch(request('/client/origin_auth?id=1', '2001:db8:3:4::1'), env)).status, 204);
  assert.equal((await fetch(request('/client/origin_auth?id=2', '2001:db8:3:4::2'), env)).status, 429);
  assert.equal((await fetch(request('/client/servers', '2001:db8:3:4::2'), env)).status, 204);
  assert.equal((await fetch(request('/client/servers', '2001:db8:3:4::3'), env)).status, 429);
  assert.ok(keys.every(key => key === 'v6:2001:db8:3:4'));
  assert.equal((await fetch(request('/assets/banner.webp'), {})).status, 204);
  assert.equal((await fetch(request('/api/site/session'), {})).status, 503);
});
