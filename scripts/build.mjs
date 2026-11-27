import { readFile, mkdir, writeFile } from 'node:fs/promises';
import { validateRegistry } from '../src/registry.mjs';

const root = new URL('../', import.meta.url);
const read = path => readFile(new URL(path, root), 'utf8');
const catalog = validateRegistry(JSON.parse(await read('registry/servers.json')));
const registryModule = (await read('src/registry.mjs')).replaceAll('export function ', 'function ');
const masterModule = (await read('src/master.mjs'))
  .replace("import { isPublicIPv4 } from './registry.mjs';", '')
  .replace('export function createMaster(', 'function createMaster(');
const starter = (await read('src/upstream/default-pdata.base64')).trim();
if (Buffer.from(starter, 'base64').length !== 56306) throw new Error('Unexpected upstream starter pdata');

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
  const config = await read('wrangler.jsonc');
  await mkdir(new URL('.wrangler/', root), { recursive: true });
  await writeFile(new URL('.wrangler/eaststar-deploy.jsonc', root), config.replace('"name": "eaststar"', `"name": "${name}"`)
    .replace('00000000-0000-0000-0000-000000000000', id).replace('./dist', '../dist').replace('./migrations', '../migrations'));
}
