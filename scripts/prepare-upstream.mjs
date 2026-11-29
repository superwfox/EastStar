import { execFileSync } from 'node:child_process';
import { copyFileSync, existsSync, mkdirSync, mkdtempSync, readFileSync, writeFileSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { join, resolve } from 'node:path';
import { fileURLToPath } from 'node:url';

const root = fileURLToPath(new URL('../', import.meta.url));
const tag = 'v1.31.16';
const commit = '1320095352372a20fce273709b1ab1c71a00a17f';
const args = process.argv.slice(2);
const verify = args.length === 1 && args[0] === '--verify';
const originIndex = args.indexOf('--origin');
if (!verify && (originIndex < 0 || !args[originIndex + 1])) throw new Error('Provide --origin https://your-master-domain');
const origin = verify ? null : new URL(args[originIndex + 1]);
if (origin && (origin.protocol !== 'https:' || origin.href !== origin.origin + '/')) throw new Error('Supply an HTTPS origin with no path, query or credentials');
const outputIndex = args.indexOf('--output');
const target = verify ? join(mkdtempSync(join(tmpdir(), 'eaststar-patch-')), 'Northstar')
  : resolve(outputIndex < 0 ? join(root, '.upstream', tag) : args[outputIndex + 1]);
if (existsSync(target)) throw new Error(`The output path already exists: ${target}`);
mkdirSync(resolve(target, '..'), { recursive: true });

const gitOptions = process.platform === 'win32' ? ['-c', 'http.sslBackend=openssl'] : [];
const git = (cwd, ...params) => execFileSync('git', [...gitOptions, ...params], { cwd, encoding: 'utf8' });
git(root, 'clone', '--depth', '1', '--branch', tag, '--single-branch', 'https://github.com/R2Northstar/Northstar.git', target);
if (git(target, 'rev-parse', 'HEAD').trim() !== commit) throw new Error(`Upstream ${tag} does not match the pinned commit`);
for (const filename of ['northstar-v1.31.16.patch', 'northstar-menu-v1.31.16.patch', 'northstar-install-v1.31.16.patch']) {
  git(target, 'apply', join(root, 'native', filename));
}
if (verify) {
  console.log(`EastStar patches apply to Northstar ${tag} (${commit}).`);
} else {
  copyFileSync(join(root, 'native', 'eaststar.inl'), join(target, 'launcher', 'primedev', 'masterserver', 'eaststar.inl'));
  copyFileSync(join(root, 'native', 'eaststar-dedicated-tui.inl'), join(target, 'launcher', 'primedev', 'dedicated', 'eaststar-dedicated-tui.inl'));
  copyFileSync(join(root, 'native', 'eaststar-install.h'), join(target, 'launcher', 'primedev', 'config', 'eaststar-install.h'));
  const serverScripts = join(target, 'mods', 'Northstar.CustomServers', 'mod', 'scripts', 'vscripts');
  copyFileSync(join(root, 'native', 'eaststar_dedicated_restart.nut'), join(serverScripts, 'eaststar_dedicated_restart.nut'));
  const vguiDir = join(target, 'mods', 'Northstar.Client', 'mod', 'materials', 'vgui');
  mkdirSync(vguiDir, { recursive: true });
  copyFileSync(join(root, 'native', 'eaststar_welcome.vtf'), join(vguiDir, 'eaststar_welcome.vtf'));
  copyFileSync(join(root, 'native', 'eaststar_client.ico'), join(target, 'launcher', 'primedev', 'primelauncher', 'eaststar_client.ico'));
  copyFileSync(join(root, 'native', 'eaststar_client.cpp'), join(target, 'launcher', 'primedev', 'primelauncher', 'eaststar_client.cpp'));
  copyFileSync(join(root, 'native', 'EastStar Client.lnk'), join(target, 'nix', 'EastStarClient.lnk'));
  for (const file of ['EastStarDedicatedServerStart.bat', 'EastStarDedicatedServerStart.ps1', 'EastStarDedicatedServerStart.cs',
    'prepare-dedicated.ps1', 'sweep.bat', 'sweep.ps1']) {
    copyFileSync(join(root, 'scripts', file), join(target, 'nix', file));
  }
  for (const path of ['mods/Northstar.Client/mod/cfg/autoexec_ns_client.cfg', 'mods/Northstar.CustomServers/mod/cfg/autoexec_ns_server.cfg']) {
    const file = join(target, path);
    const config = readFileSync(file, 'utf8').replace(/^ns_masterserver_hostname\s+"[^"]*"/m, `ns_masterserver_hostname "${origin.origin}"`);
    writeFileSync(file, `${config.trimEnd()}\nns_eaststar_enabled 1\n`);
  }
  git(target, 'submodule', 'update', '--init', '--recursive', '--depth', '1');
  git(target, 'add', '--', 'launcher', 'mods', 'nix');
  console.log(`Prepared the EastStar sources at ${target}.`);
}
