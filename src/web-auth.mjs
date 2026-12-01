import { ApiError, encoder, fail, hash, json, noStore, now, query, randomHex } from './runtime.mjs';

const oauthCookie = '__Host-eaststar_oauth';
const sessionCookie = '__Host-eaststar_web';
const oauthCallbackPath = '/api/site/auth/callback';
const oauthLifetime = 600;
const webSessionLifetime = 8 * 60 * 60;
const webTokenPattern = /^[a-f0-9]{64}$/;
const bearerPattern = /^[a-z\d._~+/\-]+=*$/i;
const githubApiHeaders = {
  Accept: 'application/vnd.github+json',
  'User-Agent': 'EastStar-Website',
  'X-GitHub-Api-Version': '2026-03-10'
};
const exchangeErrors = new Map([
  ['incorrect_client_credentials', 'oauth_credentials'],
  ['redirect_uri_mismatch', 'oauth_redirect'],
  ['bad_verification_code', 'oauth_code'],
  ['unverified_user_email', 'oauth_email']
]);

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
  return Boolean(env.DB && env.GITHUB_OAUTH_CLIENT_ID?.trim() && env.GITHUB_OAUTH_CLIENT_SECRET?.trim() &&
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
    client_id: env.GITHUB_OAUTH_CLIENT_ID.trim(),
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
    headers: { Accept: 'application/json', 'Content-Type': 'application/x-www-form-urlencoded', 'User-Agent': 'EastStar-Website' },
    body: new URLSearchParams({
      client_id: env.GITHUB_OAUTH_CLIENT_ID.trim(),
      client_secret: env.GITHUB_OAUTH_CLIENT_SECRET.trim(),
      code,
      code_verifier: verifier,
      redirect_uri: `${origin}${oauthCallbackPath}`
    }).toString(),
    redirect: 'manual',
    signal: AbortSignal.timeout(8000)
  }).catch(error => fail(502, 'oauth_exchange', error?.name === 'TimeoutError' ? 'github-timeout' : 'github-fetch'));
  const payload = await exchange.json().catch(() => fail(502, 'oauth_exchange', `github-non-json-${exchange.status}`));
  const error = exchangeErrors.get(payload?.error);
  if (error) fail(502, error);
  const token = payload?.access_token;
  if (!exchange.ok || typeof token !== 'string' || token.length > 8192 || !bearerPattern.test(token)) {
    fail(502, 'oauth_exchange', `github-invalid-token-${exchange.status}`);
  }

  return githubAccount(env, token);
}

function validGithubAccount(user) {
  const id = Number.isSafeInteger(user?.id) ? String(user.id) : user?.id;
  return typeof id === 'string' && /^[1-9][0-9]{0,19}$/.test(id) && typeof user?.login === 'string' &&
    /^[a-z\d](?:[a-z\d-]{0,37}[a-z\d])?$/i.test(user.login) ? { id, login: user.login } : null;
}

async function githubAccount(env, token) {
  const response = await fetch('https://api.github.com/user', {
    method: 'GET', headers: { ...githubApiHeaders, Authorization: `Bearer ${token}` },
    redirect: 'manual', signal: AbortSignal.timeout(6000)
  }).catch(() => null);
  const account = response?.ok && validGithubAccount(await response.json().catch(() => null));
  if (account) return account;
  if (response?.status === 429 || (response?.status === 403 &&
      (response.headers.has('Retry-After') || response.headers.get('X-RateLimit-Remaining') === '0'))) {
    fail(502, 'oauth_profile', `${response.status}/0`);
  }

  const clientId = env.GITHUB_OAUTH_CLIENT_ID.trim();
  const basic = btoa(`${clientId}:${env.GITHUB_OAUTH_CLIENT_SECRET.trim()}`);
  const checked = await fetch(`https://api.github.com/applications/${encodeURIComponent(clientId)}/token`, {
    method: 'POST',
    headers: { ...githubApiHeaders, Authorization: `Basic ${basic}`, 'Content-Type': 'application/json' },
    body: JSON.stringify({ access_token: token }),
    redirect: 'manual', signal: AbortSignal.timeout(6000)
  }).catch(() => null);
  if (checked?.ok) {
    const authorization = await checked.json().catch(() => null);
    const owner = authorization?.app?.client_id === clientId && validGithubAccount(authorization.user);
    if (owner) return owner;
  }
  fail(502, 'oauth_profile', `${response?.status ?? 0}/${checked?.status ?? 0}`);
}

export async function completeWebLogin(request, env, url) {
  const clear = webCookie(oauthCookie, '', 0);
  const failed = (code) => webRedirect(`/?login=${code}#host`, clear);
  if (!oauthAvailable(env, url)) return failed('oauth_unavailable');
  const browser = readWebCookie(request, oauthCookie);
  const state = url.searchParams.get('state');
  if (!browser || !webTokenPattern.test(state ?? '')) return failed('oauth_state');

  let phase = 'oauth_session';
  try {
    const attempt = await query(env.DB, `DELETE FROM site_oauth_attempts WHERE state_hash = ? AND browser_hash = ? AND expires > ?
      RETURNING verifier`, await hash(state), await hash(browser), now()).first();
    if (!attempt) return failed('oauth_state');
    if (url.searchParams.get('error') === 'access_denied') return failed('oauth_cancelled');
    const code = url.searchParams.get('code');
    if (!code || code.length > 512) return failed('oauth_code');
    phase = 'oauth_exchange';
    const identity = await githubIdentity(env, code, attempt.verifier, url.origin);

    phase = 'oauth_session';
    const token = randomHex(64);
    const previous = readWebCookie(request, sessionCookie);
    await env.DB.batch([
      query(env.DB, `DELETE FROM site_sessions WHERE token_hash = ? OR token_hash IN
        (SELECT token_hash FROM site_sessions WHERE expires <= ? LIMIT 32)`, previous ? await hash(previous) : '', now()),
      query(env.DB, 'INSERT INTO site_sessions VALUES (?, ?, ?, ?)',
        await hash(token), String(identity.id), identity.login, now() + webSessionLifetime)
    ]);
    return webRedirect('/#host', clear, webCookie(sessionCookie, token, webSessionLifetime));
  } catch (error) {
    if (error instanceof ApiError && error.code === 'oauth_exchange') {
      const response = failed(error.code);
      response.headers.set('X-EastStar-OAuth-Stage', error.message);
      return response;
    }
    if (error instanceof ApiError && error.code === 'oauth_profile') {
      const params = new URLSearchParams({ login: error.code, github_status: error.message });
      return webRedirect(`/?${params}#host`, clear);
    }
    return failed(error instanceof ApiError ? error.code : phase);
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

export async function webAccount(request, env, url, serverNameMaxBytes) {
  const user = await webSession(request, env);
  return json({ user: user && { login: user.login, canReview: user.canReview }, loginAvailable: oauthAvailable(env, url), serverNameMaxBytes });
}
