import { access, cp, readFile, mkdir, rm, writeFile } from 'node:fs/promises';
import { resolve } from 'node:path';
import { pathToFileURL } from 'node:url';
import { validateRegistry } from '../src/registry.mjs';

const root = new URL('../', import.meta.url);
const read = path => readFile(new URL(path, root), 'utf8');
const registryPath = 'registry/servers.json';
const output = new URL('dist/cloudflare/', root);
const workerOutput = new URL('worker/', output);
const assetsOutput = new URL('assets/', output);
const wranglerOutput = new URL('.wrangler/', root);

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

const config = JSON.parse(await read('wrangler.template.jsonc'));
const workerName = process.env.EASTSTAR_WORKER_NAME;
const databaseId = process.env.EASTSTAR_D1_ID;
if (workerName || databaseId) {
  if (!/^[a-z\d](?:[a-z\d-]{0,61}[a-z\d])?$/.test(workerName ?? '') ||
      !/^[a-f\d]{8}(?:-[a-f\d]{4}){3}-[a-f\d]{12}$/i.test(databaseId ?? '') ||
      databaseId === config.d1_databases[0].database_id) {
    throw new Error('Set a valid EASTSTAR_WORKER_NAME and a real EASTSTAR_D1_ID together');
  }
  config.name = workerName;
  config.d1_databases[0].database_id = databaseId;
}

const catalog = validateRegistry(await readRegistry());
const modules = ['registry', 'runtime', 'request-limits', 'web-auth', 'registry-notifications', 'match-services', 'anticheat', 'commendations', 'server-probes', 'server-hub', 'website', 'master'];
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

await rm(output, { recursive: true, force: true });
await Promise.all([mkdir(workerOutput, { recursive: true }), mkdir(assetsOutput, { recursive: true })]);
await Promise.all(modules.map(name => cp(new URL(`src/${name}.mjs`, root), new URL(`${name}.mjs`, workerOutput))));
await writeFile(new URL('index.mjs', workerOutput), `import { createMaster } from './master.mjs';\nimport { withRequestLimits } from './request-limits.mjs';\nimport { scheduleServerProbes } from './server-probes.mjs';\nexport { ServerStatusHub } from './server-hub.mjs';\n\nexport default {\n  fetch: withRequestLimits(createMaster(${JSON.stringify(catalog)}, ${JSON.stringify(starter)})),\n  scheduled: scheduleServerProbes\n};\n`);
await writeFile(new URL('index.txt', assetsOutput), await read('public-info.txt'));

if (hasWebsite) {
  const files = ['index.html', 'site.css', 'site.js', 'site.config.js', 'servers.js', 'refer/eaststar-ui.css'];
  await mkdir(new URL('refer/', assetsOutput), { recursive: true });
  await Promise.all(files.map(file => cp(new URL(file, websiteSource), new URL(file, assetsOutput))));
  await cp(new URL('assets/', websiteSource), new URL('assets/', assetsOutput), { recursive: true });
  await writeFile(new URL('_headers', assetsOutput), `/*
  X-Content-Type-Options: nosniff
  Referrer-Policy: no-referrer
  X-Frame-Options: DENY
  Content-Security-Policy: default-src 'self'; frame-ancestors 'none'; base-uri 'self'; form-action 'self'
`);
} else {
  await writeFile(new URL('_redirects', assetsOutput), '/ /index.txt 302\n');
}

await mkdir(wranglerOutput, { recursive: true });
await writeFile(new URL('worker.jsonc', wranglerOutput), `${JSON.stringify(config, null, 2)}\n`);
