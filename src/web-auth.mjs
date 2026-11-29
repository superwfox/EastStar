import { encoder, fail, hash, json, noStore, now, query, randomHex } from './runtime.mjs';

const oauthCookie = '__Host-eaststar_oauth';
const sessionCookie = '__Host-eaststar_web';
const oauthCallbackPath = '/api/site/auth/callback';
const oauthLifetime = 600;
const webSessionLifetime = 8 * 60 * 60;
const webTokenPattern = /^[a-f0-9]{64}$/;

function webCookie(name, value, age) {
  return `${name}=${value}; Path=/; Max-Age=${age}; HttpOnly; Secure; SameSite=Lax`;
}

function readWebCookie(request, name) {
  const prefix = `${name}=`;
  const pair = request.headers.get('Cookie')?.split(';').map(value => value.trim()).find(value => value.startsWith(prefix));
  const token = pair?.slice(prefix.length);
  return webTokenPattern.test(token ?? '') ? token : null;
}

function webRedirect(location, ...cookies) {
  const headers = new Headers({ ...noStore, Location: location, 'Referrer-Policy': 'no-referrer' });
  for (const cookie of cookies) headers.append('Set-Cookie', cookie);
  return new Response(null, { status: 303, headers });
}

export function oauthAvailable(env, url) {
  return Boolean(env.DB && env.GITHUB_OAUTH_CLIENT_ID && env.GITHUB_OAUTH_CLIENT_SECRET &&
    url.protocol === 'https:' && url.origin === env.EASTSTAR_SITE_ORIGIN);
}

export async function webSession(request, env) {
  const token = readWebCookie(request, sessionCookie);
  if (!token || !env.DB || new URL(request.url).origin !== env.EASTSTAR_SITE_ORIGIN) return null;
  const row = await query(env.DB, 'SELECT github_id, login FROM site_sessions WHERE token_hash = ? AND expires > ?',
    await hash(token), now()).first();
  if (!row) return null;
  const reviewers = (env.EASTSTAR_REVIEWER_GITHUB_IDS ?? '').split(',').map(value => value.trim());
  return { githubId: row.github_id, login: row.login, canReview: reviewers.includes(row.github_id) };
}

export async function startWebLogin(env, url) {
  if (!oauthAvailable(env, url)) return webRedirect('/?login=oauth_unavailable#host');
  const state = randomHex(64);
  const browser = randomHex(64);
  const verifier = randomHex(64);
  const expiry = now() + oauthLifetime;
  await env.DB.batch([
    query(env.DB, 'DELETE FROM site_oauth_attempts WHERE state_hash IN (SELECT state_hash FROM site_oauth_attempts WHERE expires <= ? LIMIT 32)', now()),
    query(env.DB, 'INSERT INTO site_oauth_attempts VALUES (?, ?, ?, ?)', await hash(state), await hash(browser), verifier, expiry)
  ]);

  const digest = new Uint8Array(await crypto.subtle.digest('SHA-256', encoder.encode(verifier)));
  const challenge = btoa(String.fromCharCode(...digest)).replaceAll('+', '-').replaceAll('/', '_').replace(/=+$/, '');
  const authorize = new URL('https://github.com/login/oauth/authorize');
  authorize.search = new URLSearchParams({
    client_id: env.GITHUB_OAUTH_CLIENT_ID,
    redirect_uri: `${url.origin}${oauthCallbackPath}`,
    scope: 'read:user',
    state,
    code_challenge: challenge,
    code_challenge_method: 'S256'
  });
  return webRedirect(authorize.href, webCookie(oauthCookie, browser, oauthLifetime));
}

async function githubIdentity(env, code, verifier, origin) {
  const exchange = await fetch('https://github.com/login/oauth/access_token', {
    method: 'POST',
    headers: { Accept: 'application/json' },
    body: new URLSearchParams({
      client_id: env.GITHUB_OAUTH_CLIENT_ID,
      client_secret: env.GITHUB_OAUTH_CLIENT_SECRET,
      code,
      code_verifier: verifier,
      redirect_uri: `${origin}${oauthCallbackPath}`
    }),
    redirect: 'error',
    signal: AbortSignal.timeout(8000)
  });
  if (!exchange.ok) return null;
  const { access_token: token } = await exchange.json();
  if (typeof token !== 'string' || !/^[\w]{20,300}$/.test(token)) return null;

  const response = await fetch('https://api.github.com/user', {
    headers: { Authorization: `Bearer ${token}`, Accept: 'application/vnd.github+json', 'User-Agent': 'EastStar-Website' },
    redirect: 'error',
    signal: AbortSignal.timeout(8000)
  });
  if (!response.ok) return null;
  const user = await response.json();
  if (!Number.isSafeInteger(user.id) || user.id < 1 || typeof user.login !== 'string' ||
      !/^[a-z\d](?:[a-z\d-]{0,37}[a-z\d])?$/i.test(user.login)) return null;
  return user;
}

export async function completeWebLogin(request, env, url) {
  const clear = webCookie(oauthCookie, '', 0);
  const failed = (code) => webRedirect(`/?login=${code}#host`, clear);
  if (!oauthAvailable(env, url)) return failed('oauth_unavailable');
  const browser = readWebCookie(request, oauthCookie);
  const state = url.searchParams.get('state');
  if (!browser || !webTokenPattern.test(state ?? '')) return failed('oauth_failed');

  try {
    const attempt = await query(env.DB, `DELETE FROM site_oauth_attempts WHERE state_hash = ? AND browser_hash = ? AND expires > ?
      RETURNING verifier`, await hash(state), await hash(browser), now()).first();
    if (!attempt) return failed('oauth_failed');
    if (url.searchParams.get('error') === 'access_denied') return failed('oauth_cancelled');
    const code = url.searchParams.get('code');
    if (!code || code.length > 512) return failed('oauth_failed');
    const identity = await githubIdentity(env, code, attempt.verifier, url.origin);
    if (!identity) return failed('oauth_failed');

    const token = randomHex(64);
    const previous = readWebCookie(request, sessionCookie);
    await env.DB.batch([
      query(env.DB, `DELETE FROM site_sessions WHERE token_hash = ? OR token_hash IN
        (SELECT token_hash FROM site_sessions WHERE expires <= ? LIMIT 32)`, previous ? await hash(previous) : '', now()),
      query(env.DB, 'INSERT INTO site_sessions VALUES (?, ?, ?, ?)',
        await hash(token), String(identity.id), identity.login, now() + webSessionLifetime)
    ]);
    return webRedirect('/#host', clear, webCookie(sessionCookie, token, webSessionLifetime));
  } catch {
    return failed('oauth_failed');
  }
}

export async function endWebSession(request, env) {
  const token = readWebCookie(request, sessionCookie);
  if (token) await query(env.DB, 'DELETE FROM site_sessions WHERE token_hash = ?', await hash(token)).run();
  return Response.json({ success: true }, {
    headers: { ...noStore, 'Set-Cookie': webCookie(sessionCookie, '', 0) }
  });
}

export async function requireWebSession(request, env, reviewer = false) {
  const user = await webSession(request, env);
  if (!user) fail(401, 'signed_out');
  if (reviewer && !user.canReview) fail(403, 'forbidden');
  return user;
}

export async function webAccount(request, env, url) {
  const user = await webSession(request, env);
  return json({ user: user && { login: user.login, canReview: user.canReview }, loginAvailable: oauthAvailable(env, url) });
}
