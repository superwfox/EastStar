import { DurableObject } from 'cloudflare:workers';
import { encoder, now } from './runtime.mjs';

const idPattern = /^[a-f0-9]{32}$/;
const uidPattern = /^[1-9][0-9]{0,19}$/;
const maxFrameBytes = 1024;

function validText(value, maximum = 31) {
  return typeof value === 'string' && encoder.encode(value).byteLength <= maximum && !/[\u0000-\u001f\u007f]/.test(value);
}

function validInt(value, minimum, maximum) {
  return Number.isInteger(value) && value >= minimum && value <= maximum;
}

function decodeHeaderField(raw) {
  if (typeof raw !== 'string') return null;
  try {
    const value = decodeURIComponent(raw);
    return validText(value, 31) ? value : null;
  } catch {
    return null;
  }
}

function safeClose(ws, code = 1000, reason = 'closed') {
  const validCode = Number.isInteger(code) && ((code >= 1000 && code <= 1014 && code !== 1004 && code !== 1005 && code !== 1006) || (code >= 3000 && code <= 4999)) ? code : 1000;
  try {
    ws.close(validCode, typeof reason === 'string' ? reason.slice(0, 120) : 'closed');
  } catch {}
}

function markReplacedAndClose(ws, reason = 'replaced') {
  try {
    const attachment = ws.deserializeAttachment();
    ws.serializeAttachment({ ...(attachment && typeof attachment === 'object' ? attachment : null), replaced: true });
  } catch {}
  safeClose(ws, 1000, reason);
}

export class ServerStatusHub extends DurableObject {
  constructor(ctx, env) {
    super(ctx, env);
    this.ctx.setWebSocketAutoResponse(
      new WebSocketRequestResponsePair('{"type":"ping"}', '{"type":"pong"}')
    );
  }

  async fetch(request) {
    if (request.headers.get('Upgrade')?.toLowerCase() !== 'websocket') {
      return new Response('Expected WebSocket upgrade', { status: 426 });
    }
    const serverId = request.headers.get('X-EastStar-Hub-Server') ?? '';
    const bootId = request.headers.get('X-EastStar-Hub-Boot') ?? '';
    const maxPlayers = Number(request.headers.get('X-EastStar-Hub-MaxPlayers'));
    const map = decodeHeaderField(request.headers.get('X-EastStar-Hub-Map') ?? '');
    const playlist = decodeHeaderField(request.headers.get('X-EastStar-Hub-Playlist') ?? '');

    if (!idPattern.test(serverId) || !idPattern.test(bootId) || !validInt(maxPlayers, 1, 255) || map === null || playlist === null) {
      return new Response('Invalid server metadata', { status: 400 });
    }

    for (const existing of this.ctx.getWebSockets(serverId)) {
      markReplacedAndClose(existing, 'replaced');
    }

    const pair = new WebSocketPair();
    const [clientWs, serverWs] = Object.values(pair);
    this.ctx.acceptWebSocket(serverWs, [serverId]);
    serverWs.serializeAttachment({
      serverId,
      bootId,
      playerCount: 0,
      maxPlayers,
      map,
      playlist,
      updatedAt: now()
    });
    return new Response(null, { status: 101, webSocket: clientWs });
  }

  async webSocketMessage(ws, message) {
    if (typeof message !== 'string' || encoder.encode(message).byteLength > maxFrameBytes) {
      safeClose(ws, 1008, 'invalid_frame');
      return;
    }
    let data;
    try {
      data = JSON.parse(message);
    } catch {
      safeClose(ws, 1008, 'invalid_json');
      return;
    }
    if (!data || typeof data !== 'object' || Array.isArray(data)) {
      safeClose(ws, 1008, 'invalid_payload');
      return;
    }
    if (data.type === 'ping') {
      try {
        ws.send('{"type":"pong"}');
      } catch {}
      return;
    }
    if (data.type !== 'state') return;

    const current = ws.deserializeAttachment();
    if (current?.replaced === true) {
      safeClose(ws, 1000, 'replaced');
      return;
    }
    if (!current || !idPattern.test(current.serverId ?? '') || !idPattern.test(current.bootId ?? '')) {
      safeClose(ws, 1008, 'missing_state');
      return;
    }

    if (!validInt(data.playerCount, 0, 255) || !validInt(data.maxPlayers, 1, 255) ||
        !validText(data.map, 31) || !validText(data.playlist, 31)) {
      return;
    }

    ws.serializeAttachment({
      serverId: current.serverId,
      bootId: current.bootId,
      playerCount: data.playerCount,
      maxPlayers: data.maxPlayers,
      map: data.map,
      playlist: data.playlist,
      updatedAt: now()
    });
  }

  async webSocketClose(ws, code, reason) {
    safeClose(ws, code, reason);
  }

  async webSocketError(ws) {
    safeClose(ws, 1011, 'error');
  }

  getSnapshot() {
    const snapshot = {};
    for (const ws of this.ctx.getWebSockets()) {
      const state = ws.deserializeAttachment();
      if (!state?.serverId || state.replaced === true) continue;
      const existing = snapshot[state.serverId];
      if (!existing || (state.updatedAt ?? 0) >= (existing.updatedAt ?? 0)) {
        snapshot[state.serverId] = state;
      }
    }
    return snapshot;
  }

  disconnectServer(serverId, bootId) {
    if (typeof serverId !== 'string' || !idPattern.test(serverId)) return 0;
    if (bootId !== undefined && bootId !== null && (typeof bootId !== 'string' || !idPattern.test(bootId))) return 0;
    let closed = 0;
    for (const ws of this.ctx.getWebSockets(serverId)) {
      const state = ws.deserializeAttachment();
      if (state?.serverId && state.serverId !== serverId) continue;
      if (bootId && state?.bootId !== bootId) continue;
      markReplacedAndClose(ws, 'replaced');
      closed++;
    }
    return closed;
  }

  broadcastKick(uid) {
    if (typeof uid !== 'string' || !uidPattern.test(uid) || BigInt(uid) > 18446744073709551615n) return 0;
    const payload = JSON.stringify({ type: 'kick', uid });
    let sent = 0;
    for (const ws of this.ctx.getWebSockets()) {
      if (ws.deserializeAttachment()?.replaced === true) continue;
      try {
        ws.send(payload);
        sent++;
      } catch {}
    }
    return sent;
  }
}
