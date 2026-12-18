import { isIP } from 'node:net';
import { noStore, safeEqual } from './runtime.mjs';

const apiPath = /^\/(?:client|server|accounts|api\/site)(?:\/|$)/;
const keyPattern = /^[a-f0-9]{64}$/;
const loginPaths = new Map([
  ['/client/origin_auth', 'ea'],
  ['/api/site/auth/github', 'github'],
  ['/api/site/auth/callback', 'github']
]);
const publicReads = new Map([
  ['/client/servers', 'game-servers'],
  ['/api/site/servers', 'web-servers'],
  ['/api/site/reports', 'reports']
]);

function source(request) {
  const address = request.headers.get('CF-Connecting-IP') ?? '';
  const family = isIP(address);
  if (family === 4) return `v4:${address}`;
  if (family !== 6 || address.includes('%')) return 'unknown';

  const canonical = new URL(`http://[${address}]/`).hostname.slice(1, -1);
  const [left, right] = canonical.split('::');
  const head = left ? left.split(':') : [];
  const tail = right ? right.split(':') : [];
  const groups = [...head, ...Array(8 - head.length - tail.length).fill('0'), ...tail];
  if (groups.slice(0, 5).every(group => group === '0') && groups[5] === 'ffff') {
    const first = parseInt(groups[6], 16);
    const last = parseInt(groups[7], 16);
    return `v4:${first >> 8}.${first & 255}.${last >> 8}.${last & 255}`;
  }
  return `v6:${groups.slice(0, 4).join(':')}`;
}

function response(path, status) {
  const limited = status === 429;
  const site = path.startsWith('/api/site');
  const code = limited ? 'RATE_LIMITED' : 'INTERNAL_SERVER_ERROR';
  const message = limited ? 'Too many requests. Try again later.' : 'EastStar is temporarily unavailable';
  const error = site ? code.toLowerCase() : { enum: code, msg: message };
  return Response.json({ success: false, error }, {
    status,
    headers: { ...noStore, 'Retry-After': limited ? '60' : '5' }
  });
}

export function withRequestLimits(handle) {
  return async (request, env, ctx) => {
    const path = new URL(request.url).pathname;
    if (apiPath.test(path)) {
      const key = env.EASTSTAR_RATE_LIMIT_BYPASS_KEY ?? '';
      const bypass = keyPattern.test(key) && safeEqual(request.headers.get('X-EastStar-Rate-Limit-Key'), key);
      if (!bypass) {
        try {
          // Only the Cloudflare source address and fixed route buckets are used before authentication.
          const ip = source(request);
          if (!(await env.EASTSTAR_API_IP_LIMIT.limit({ key: ip })).success) return response(path, 429);

          const login = loginPaths.get(path);
          if (login && (
            !(await env.EASTSTAR_LOGIN_IP_LIMIT.limit({ key: `${login}:${ip}` })).success ||
            !(await env.EASTSTAR_LOGIN_SERVICE_LIMIT.limit({ key: login })).success
          )) return response(path, 429);

          const read = publicReads.get(path);
          if (read && !(await env.EASTSTAR_PUBLIC_IP_LIMIT.limit({ key: `${read}:${ip}` })).success) {
            return response(path, 429);
          }
        } catch {
          if (path === '/server/ttdm_authorize') {
            const trace = request.headers.get('X-TTDM-Request-Id') ?? '';
            const requestId = /^[a-f0-9]{8}-(?:[a-f0-9]{4}-){3}[a-f0-9]{12}$/.test(trace) ? trace : null;
            console.error('TTDM authorization failed', { requestId, stage: 'ip_limit' });
          }
          return response(path, 503);
        }
      }
    }
    return handle(request, env, ctx);
  };
}
