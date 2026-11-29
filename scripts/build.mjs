import { readFile, mkdir, writeFile } from 'node:fs/promises';
import { validateRegistry } from '../src/registry.mjs';

const root = new URL('../', import.meta.url);
const read = path => readFile(new URL(path, root), 'utf8');
const registryPath = 'registry/servers.json';

async function readRegistry() {
  const repository = process.env.EASTSTAR_REGISTRY_REPOSITORY;
  const token = process.env.EASTSTAR_REGISTRY_TOKEN;
  if (!repository && !token) return JSON.parse(await read(registryPath));
  if (!/^[a-z\d][a-z\d-]*\/[a-z\d_.-]+$/i.test(repository ?? '') || !token) {
    throw new Error('Set EASTSTAR_REGISTRY_REPOSITORY and EASTSTAR_REGISTRY_TOKEN to load the private server registry');
  }

  const response = await fetch(`https://api.github.com/repos/${repository}/contents/${registryPath}?ref=main`, {
    headers: { Accept: 'application/vnd.github.raw+json', Authorization: `Bearer ${token}` },
    redirect: 'error',
    signal: AbortSignal.timeout(15000)
  });
  if (!response.ok) throw new Error(`Could not load the private server registry (GitHub HTTP ${response.status})`);
  return response.json();
}

const catalog = validateRegistry(await readRegistry());
const registryModule = (await read('src/registry.mjs')).replaceAll('export function ', 'function ');
const masterModule = (await read('src/master.mjs'))
  .replace("import { isPublicIPv4 } from './registry.mjs';", '')
  .replace('export function createMaster(', 'function createMaster(');
const starterPdata = Buffer.from((await read('src/upstream/default-pdata.base64')).trim(), 'base64');
if (starterPdata.length !== 56306 || starterPdata.readUInt32LE(0) !== 231) throw new Error('Unexpected upstream starter pdata');
// Version 231 stores credits as the fifth 32-bit field in the persistence schema.
starterPdata.writeInt32LE(5000, 16);
const starter = starterPdata.toString('base64');

await mkdir(new URL('dist/', root), { recursive: true });
await writeFile(new URL('dist/_worker.js', root), `${registryModule}\n${masterModule}\nexport default { fetch: createMaster(${JSON.stringify(catalog)}, ${JSON.stringify(starter)}) };\n`);
await writeFile(new URL('dist/index.txt', root), await read('public-info.txt'));
await writeFile(new URL('dist/_redirects', root), '/ /index.txt 302\n');
await writeFile(new URL('dist/_routes.json', root), JSON.stringify({ version: 1, include: ['/client/*', '/server/*', '/accounts/*'], exclude: [] }));

if (process.env.EASTSTAR_D1_ID || process.env.EASTSTAR_PAGES_PROJECT) {
  const id = process.env.EASTSTAR_D1_ID ?? '';
  const name = process.env.EASTSTAR_PAGES_PROJECT ?? '';
  if (!/^[a-f\d]{8}(?:-[a-f\d]{4}){3}-[a-f\d]{12}$/i.test(id) || !/^[a-z\d][a-z\d-]*$/.test(name) ||
      id === '00000000-0000-0000-0000-000000000000') throw new Error('Set a real Pages project and D1 database ID');
  const config = await read('wrangler.template.jsonc');
  await mkdir(new URL('.wrangler/', root), { recursive: true });
  await writeFile(new URL('.wrangler/wrangler.jsonc', root), config.replace('"name": "eaststar"', `"name": "${name}"`)
    .replace('00000000-0000-0000-0000-000000000000', id).replace('./dist', '../dist').replace('./migrations', '../migrations'));
}
