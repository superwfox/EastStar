import { isIP } from 'node:net';

const serverIdPattern = /^[a-f0-9]{32}$/;
const loginPattern = /^[a-z\d](?:[a-z\d-]{0,37}[a-z\d])?$/i;
const hostPattern = /^(?:[a-z\d](?:[a-z\d-]{0,61}[a-z\d])?\.)+[a-z\d](?:[a-z\d-]{0,61}[a-z\d])?$/;

export function isServerId(value) {
  return typeof value === 'string' && serverIdPattern.test(value);
}

export function isRegistryHost(value) {
  return typeof value === 'string' && value.length <= 253 && (isIP(value) ? isPublicIPv4(value) : hostPattern.test(value));
}

export function isPublicIPv4(address) {
  if (isIP(address) !== 4) return false;
  const [a, b, c] = address.split('.').map(Number);
  return a > 0 && a < 224 && a !== 10 && a !== 127 &&
    !(a === 100 && b >= 64 && b <= 127) && !(a === 169 && b === 254) &&
    !(a === 172 && b >= 16 && b <= 31) && !(a === 192 && b === 168) &&
    !(a === 192 && b === 0 && (c === 0 || c === 2)) &&
    !(a === 198 && (b === 18 || b === 19 || (b === 51 && c === 100))) &&
    !(a === 203 && b === 0 && c === 113);
}

export function validateRegistry(rows) {
  if (!Array.isArray(rows)) throw new Error('The server registry must be an array');
  const ids = new Set();
  const addresses = new Set();
  return rows.map((row, index) => {
    if (row === null || typeof row !== 'object' || Object.keys(row).sort().join(',') !== 'host,id,owner,port') {
      throw new Error(`Entry ${index + 1} must contain id, owner, host and port`);
    }
    const { id, owner, host, port } = row;
    if (!isServerId(id) || ids.has(id)) throw new Error(`Invalid or duplicate server ID at entry ${index + 1}`);
    if (typeof owner !== 'string' || !loginPattern.test(owner)) throw new Error(`Invalid GitHub owner at entry ${index + 1}`);
    if (!isRegistryHost(host)) {
      throw new Error(`Entry ${index + 1} needs a lowercase DNS name or a public IPv4 address`);
    }
    if (!Number.isInteger(port) || port < 1 || port > 65535 || addresses.has(`${host}:${port}`)) {
      throw new Error(`Invalid port or duplicate endpoint at entry ${index + 1}`);
    }
    ids.add(id);
    addresses.add(`${host}:${port}`);
    return { id, owner: owner.toLowerCase(), host, port };
  });
}
