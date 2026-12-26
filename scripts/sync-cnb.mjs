import { createHash } from 'node:crypto';
import { setTimeout as delay } from 'node:timers/promises';

const { CNB_TOKEN, GITHUB_TOKEN, GITHUB_REPOSITORY, RELEASE_TAG } = process.env;
if (!RELEASE_TAG || !CNB_TOKEN || !GITHUB_TOKEN || !GITHUB_REPOSITORY) throw new Error('Missing CNB_TOKEN or GitHub configuration');
const tag = encodeURIComponent('正式版');
const name = 'EastStar.release.zip';
const repo = '/EastStarCNB/EastStar/-/releases';
const api = 'https://api.cnb.cool';
const mirror = 'https://cnb.cool' + repo + '/download/' + tag + '/' + name;
const sha256 = bytes => createHash('sha256').update(bytes).digest('hex');

async function request(label, url, options = {}) {
  const response = await fetch(url, { signal: AbortSignal.timeout(300000), ...options })
    .catch(() => { throw new Error(label + ' network failure'); });
  if (!response.ok) throw new Error(label + ' HTTP ' + response.status);
  return response;
}

async function github(path, accept = 'application/vnd.github+json') {
  return request('GitHub release', 'https://api.github.com/repos/' + GITHUB_REPOSITORY + '/releases/' + path, {
    headers: { Authorization: 'Bearer ' + GITHUB_TOKEN, Accept: accept }
  });
}

async function cnb(path, body, method = body ? 'POST' : 'GET') {
  const url = new URL(path, api);
  if (url.origin !== api || url.username || url.password) throw new Error('Unexpected CNB API origin');
  return request('CNB API', url, {
    redirect: 'error', method,
    headers: { Authorization: 'Bearer ' + CNB_TOKEN, 'Content-Type': 'application/json', Accept: 'application/json' },
    body: body && JSON.stringify(body)
  });
}

const release = await (await github('tags/' + encodeURIComponent(RELEASE_TAG))).json();
const latest = await (await github('latest')).json();
if (latest.id !== release.id) throw new Error('Refusing to replace the mirror with a superseded release');
if (release.draft || release.prerelease || !/^v1\.31\.16-lts\.\d+\.\d+$/.test(release.tag_name) ||
    release.tag_name !== RELEASE_TAG) throw new Error('Unexpected GitHub release');
async function asset(filename) {
  const entry = release.assets.find(item => item.name === filename);
  if (!entry?.size) throw new Error('Missing ' + filename);
  const data = Buffer.from(await (await github('assets/' + entry.id, 'application/octet-stream')).arrayBuffer());
  if (data.length !== entry.size) throw new Error('Incomplete ' + filename);
  return data;
}
const zip = await asset('EastStar.release.v1.31.16.zip');
const checksum = sha256(zip);
const sums = (await asset('SHA256SUMS')).toString().split(/\r?\n/);
if (!sums.includes(checksum + '  EastStar.release.v1.31.16.zip')) throw new Error('GitHub checksum mismatch');
console.log(release.tag_name, zip.length, checksum);

const target = await (await cnb(repo + '/tags/' + tag)).json();
if (!target.id || target.tag_name !== '正式版' || target.draft) throw new Error('CNB 正式版 release unavailable');
const releasePath = repo + '/' + encodeURIComponent(target.id);
async function uploadZip() {
  const upload = await (await cnb(releasePath + '/asset-upload-url',
    { asset_name: name, size: zip.length, overwrite: true, ttl: 0 })).json();
  if (!upload.upload_url?.startsWith('https://') || !upload.verify_url ||
      new URL(upload.verify_url, api).origin !== api) throw new Error('Invalid CNB upload response');
  await request('CNB storage', upload.upload_url, { method: 'PUT', body: zip, redirect: 'error' });
  await cnb(upload.verify_url, {});
}

if (!process.argv.includes('--notes-only')) await uploadZip();

for (const wait of [0, 5000, 15000, 30000]) {
  await delay(wait);
  const result = await request('CNB public download', mirror, { headers: { 'Cache-Control': 'no-cache' } })
    .then(res => res.arrayBuffer()).catch(() => null);
  if (result?.byteLength === zip.length && sha256(Buffer.from(result)) === checksum) {
    console.log('Verified', mirror);
    break;
  }
  if (wait === 30000) throw new Error('Public CNB ZIP did not match GitHub after upload');
}

// package.yml publishes git log -1 --format=%B as the release body.
const message = release.body?.trim();
if (!message) throw new Error('Missing game release commit message');
const current = await (await cnb(releasePath)).json();
if (current.tag_name !== '正式版' || current.draft) throw new Error('CNB release changed');
const install = 'https://eaststar-document.pages.dev/install/';
const start = current.body?.indexOf(install) ?? -1;
if (start < 0) throw new Error('Installation section missing; refusing to overwrite CNB notes');
const end = current.body.indexOf('\n', start);
const intro = end < 0 ? current.body : current.body.slice(0, end);
// The installation line uses a Setext heading. Keep its underline with the intro.
const notes = { name: 'EastStar LTS ' + RELEASE_TAG, body: intro.trimEnd() + '\n---\n\n' + message };
if (current.name !== notes.name || current.body.trimEnd() !== notes.body) {
  await cnb(releasePath, notes, 'PATCH');
}
const saved = await (await cnb(releasePath)).json();
const normalize = value => value.replaceAll('\r\n', '\n').trimEnd();
if (saved.tag_name !== '正式版' || saved.name !== notes.name || normalize(saved.body) !== normalize(notes.body))
  throw new Error('CNB release notes verification failed');
console.log('Verified CNB release notes for', saved.name);
