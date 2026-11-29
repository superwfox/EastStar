import { access, cp, readFile, mkdir, writeFile } from 'node:fs/promises';
import { resolve } from 'node:path';
import { pathToFileURL } from 'node:url';
import { validateRegistry } from '../src/registry.mjs';

const root = new URL('../', import.meta.url);
const read = path => readFile(new URL(path, root), 'utf8');
const registryPath = 'registry/servers.json';
const output = new URL('dist/', root);

async function readRegistry() {
  if (process.env.EASTSTAR_REGISTRY_SOURCE === 'd1') return [];
  const repository = process.env.EASTSTAR_REGISTRY_REPOSITORY;
  const token = process.env.EASTSTAR_REGISTRY_TOKEN;
  if (!repository && !token) {
    const sibling = new URL(`../EastStar-Registry/${registryPath}`, root);
    const local = await readFile(sibling, 'utf8').catch((error) => {
      if (error.code !== 'ENOENT') throw error;
      return read(registryPath);
    });
    return JSON.parse(local);
  }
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
const modules = ['registry', 'runtime', 'web-auth', 'registry-notifications', 'website', 'master'];
const worker = (await Promise.all(modules.map(name => read(`src/${name}.mjs`))))
  .map(source => source.replace(/^import .+ from '\.\/[^']+';\r?\n/gm, '').replace(/^export /gm, ''))
  .join('\n');
const starterPdata = Buffer.from((await read('src/upstream/default-pdata.base64')).trim(), 'base64');
if (starterPdata.length !== 56306 || starterPdata.readUInt32LE(0) !== 231) throw new Error('Unexpected upstream starter pdata');
// Version 231 stores credits as the fifth 32-bit field in the persistence schema.
starterPdata.writeInt32LE(5000, 16);
const starter = starterPdata.toString('base64');

const configuredWebsite = process.env.EASTSTAR_WEB_DIR;
const websiteSource = configuredWebsite ? new URL('./', pathToFileURL(resolve(configuredWebsite, 'index.html'))) : new URL('../EastStar-Web/', root);
const hasWebsite = await access(new URL('index.html', websiteSource)).then(() => true, (error) => {
  if (error.code !== 'ENOENT' || configuredWebsite) throw error;
  return false;
});

await mkdir(output, { recursive: true });
await writeFile(new URL('_worker.js', output), `${worker}\nexport default { fetch: createMaster(${JSON.stringify(catalog)}, ${JSON.stringify(starter)}) };\n`);
await writeFile(new URL('index.txt', output), await read('public-info.txt'));
await writeFile(new URL('_redirects', output), hasWebsite ? '# The website serves the root route.\n' : '/ /index.txt 302\n');
await writeFile(new URL('_routes.json', output), JSON.stringify({
  version: 1, include: ['/client/*', '/server/*', '/accounts/*', '/api/site/*'], exclude: []
}));

if (hasWebsite) {
  const files = ['index.html', 'site.css', 'site.js', 'site.config.js', 'servers.js', 'refer/eaststar-ui.css'];
  await mkdir(new URL('refer/', output), { recursive: true });
  await Promise.all(files.map(file => cp(new URL(file, websiteSource), new URL(file, output))));
  await cp(new URL('assets/', websiteSource), new URL('assets/', output), { recursive: true });
  await writeFile(new URL('_headers', output), `/*
  X-Content-Type-Options: nosniff
  Referrer-Policy: no-referrer
  X-Frame-Options: DENY
  Content-Security-Policy: default-src 'self'; frame-ancestors 'none'; base-uri 'self'; form-action 'self'
`);
}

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
