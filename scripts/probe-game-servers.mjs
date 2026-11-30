import { createSocket } from 'node:dgram';
import { setTimeout as wait } from 'node:timers/promises';
import { isPublicIPv4 } from '../src/registry.mjs';

const token = process.env.EASTSTAR_PROBE_TOKEN;
const origin = new URL(process.env.EASTSTAR_PROBE_ORIGIN ?? 'https://eaststar.top');
const runOnce = process.argv.includes('--once');
const local = origin.protocol === 'http:' && ['localhost', '127.0.0.1', '[::1]'].includes(origin.hostname);
if (!/^[a-f0-9]{64}$/.test(token ?? '')) throw new Error('Set EASTSTAR_PROBE_TOKEN to the Worker probe token');
if (!(local || origin.protocol === 'https:') || origin.href !== origin.origin + '/') {
  throw new Error('EASTSTAR_PROBE_ORIGIN must be an HTTPS origin (HTTP loopback is allowed for local testing)');
}

const header = Buffer.from('ffffffff547369677265713100', 'hex');
const pollDelay = 20000;

async function request(action, body) {
  const response = await fetch(new URL('/server/status-probe/' + action, origin), {
    method: 'POST',
    headers: { Authorization: 'Bearer ' + token, 'Content-Type': 'application/json' },
    body: body && JSON.stringify(body),
    redirect: 'error',
    signal: AbortSignal.timeout(8000)
  });
  if (!response.ok) throw new Error('Worker returned HTTP ' + response.status + ' for ' + action);
  return response.json();
}

function send(socket, { address, port, payload, signature, challenge }) {
  if (!isPublicIPv4(address) || !Number.isInteger(port) || port < 1 || port > 65535 ||
      typeof payload !== 'string' || Buffer.byteLength(payload) > 512 ||
      !/^[a-f0-9]{64}$/.test(signature) || !/^[a-f0-9]{32}$/.test(challenge)) return null;
  const packet = Buffer.concat([header, Buffer.from(signature, 'hex'), Buffer.from(payload)]);
  return new Promise(resolve => socket.send(packet, port, address, error => resolve(error ? null : challenge)));
}

async function probe() {
  const { jobs } = await request('jobs');
  if (!Array.isArray(jobs) || jobs.length > 32) throw new Error('Worker returned an invalid probe batch');
  if (!jobs.length) return 0;
  const socket = createSocket('udp4');
  const sent = [];
  try {
    for (const job of jobs) {
      const challenge = await send(socket, job);
      if (challenge) sent.push(challenge);
    }
  } finally {
    socket.close();
  }
  if (sent.length) {
    await request('sent', { challenges: sent });
    console.log('Dispatched ' + sent.length + ' game-port probe(s).');
  }
  return jobs.length;
}

do {
  try {
    // Drain a complete scheduled window even when it has several batches.
    while (await probe() === 32) {}
  } catch (error) {
    console.error('Server status probe: ' + error.message);
    if (runOnce) process.exitCode = 1;
  }
  if (!runOnce) await wait(pollDelay);
} while (!runOnce);
