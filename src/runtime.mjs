export const encoder = new TextEncoder();
export const noStore = { 'Cache-Control': 'no-store' };
export const now = () => Math.floor(Date.now() / 1000);

export class ApiError extends Error {
  constructor(status, code, message) {
    super(message);
    this.status = status;
    this.code = code;
  }
}

export function fail(status, code, message) {
  throw new ApiError(status, code, message);
}

export function json(value, status = 200) {
  return Response.json(value, { status, headers: noStore });
}

export function randomHex(length) {
  return hex(crypto.getRandomValues(new Uint8Array(Math.ceil(length / 2)))).slice(0, length);
}

export function hex(bytes) {
  return Array.from(bytes, byte => byte.toString(16).padStart(2, '0')).join('');
}

export async function hash(value) {
  const bytes = typeof value === 'string' ? encoder.encode(value) : value;
  return hex(new Uint8Array(await crypto.subtle.digest('SHA-256', bytes)));
}

export async function sign(secret, text) {
  const key = await crypto.subtle.importKey('raw', encoder.encode(secret), { name: 'HMAC', hash: 'SHA-256' }, false, ['sign']);
  return new Uint8Array(await crypto.subtle.sign('HMAC', key, encoder.encode(text)));
}

export function safeEqual(left, right) {
  if (typeof left !== 'string' || typeof right !== 'string' || left.length !== right.length) return false;
  let mismatch = 0;
  for (let i = 0; i < left.length; i++) mismatch |= left.charCodeAt(i) ^ right.charCodeAt(i);
  return mismatch === 0;
}

export function query(db, sql, ...parameters) {
  return db.prepare(sql).bind(...parameters);
}

export async function readBody(request, limit) {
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
  return new Blob(pieces);
}
