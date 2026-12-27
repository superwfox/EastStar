import { execFileSync } from 'node:child_process';
import { copyFileSync, cpSync, existsSync, mkdirSync, mkdtempSync, readdirSync, readFileSync, renameSync, rmSync, writeFileSync } from 'node:fs';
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
const clone = (destination) => git(root, 'clone', '--depth', '1', '--branch', tag, '--single-branch', 'https://github.com/R2Northstar/Northstar.git', destination);
const sourceCache = !verify && process.env.EASTSTAR_UPSTREAM_CACHE;
if (sourceCache) {
  const cache = resolve(sourceCache, commit);
  if (!existsSync(cache)) {
    mkdirSync(resolve(cache, '..'), { recursive: true });
    const staging = mkdtempSync(join(resolve(cache, '..'), '.clone-'));
    try {
      const clean = join(staging, 'Northstar');
      clone(clean);
      if (git(clean, 'rev-parse', 'HEAD').trim() !== commit) throw new Error('Unexpected upstream cache commit');
      git(clean, 'submodule', 'update', '--init', '--recursive', '--depth', '1');
      renameSync(clean, cache);
    } finally {
      rmSync(staging, { recursive: true, force: true });
    }
  }
  let valid = false;
  try {
    valid = git(cache, 'rev-parse', 'HEAD').trim() === commit &&
      !git(cache, 'status', '--porcelain', '--ignore-submodules=none').trim() &&
      !git(cache, 'submodule', 'status', '--recursive').split('\n').some(line => /^[+U-]/.test(line));
  } catch {
    console.warn('Unable to validate upstream cache.');
  }
  if (valid) {
    // Keep the cached checkout untouched; apply every EastStar patch to a fresh copy.
    cpSync(cache, target, { recursive: true, verbatimSymlinks: true });
    console.log(`Using pristine upstream checkout ${commit}.`);
  } else {
    console.warn('Invalid upstream cache; cloning from upstream instead. Delete the stale Actions cache.');
    clone(target);
  }
} else {
  clone(target);
}
if (git(target, 'rev-parse', 'HEAD').trim() !== commit) throw new Error(`Upstream ${tag} does not match the pinned commit`);
for (const filename of ['northstar-v1.31.16.patch', 'northstar-menu-v1.31.16.patch',
  'northstar-install-v1.31.16.patch', 'northstar-status-probe.patch', 'northstar-title.patch',
  'northstar-balance.patch', 'northstar-team-switch.patch', 'northstar-lobby-connection.patch',
  'northstar-heartbeat.patch', 'northstar-window-icon.patch', 'northstar-handling.patch',
  'northstar-match-setup.patch', 'northstar-menu-auth-retry.patch', 'northstar-websocket.patch',
  'northstar-version.patch', 'northstar-map-pool.patch', 'northstar-join-retry.patch', 'northstar-commendations.patch', 'northstar-friends.patch', 'northstar-mod-warning.patch', 'northstar-chat-mute-guard.patch',
  'northstar-campaign.patch', 'northstar-campaign-scripts.patch']) {
  // Upstream includes CRLF files whose patch context must retain the carriage returns.
  git(target, '-c', 'core.whitespace=cr-at-eol', 'apply', join(root, 'native', filename));
}
const serverMods = readdirSync(join(root, 'mods'), { withFileTypes: true })
  .filter(entry => entry.isDirectory() && entry.name.startsWith('EastStar.'))
  .map(entry => entry.name).sort();
if (!serverMods.length || serverMods.some(name => !/^EastStar\.[A-Za-z0-9]+$/.test(name)))
  throw new Error('Invalid server mod directory list');

const managerDir = join(target, 'launcher', 'primedev', 'mods');
const managerFile = join(managerDir, 'modmanager.cpp');
let manager = readFileSync(managerFile, 'utf8').replaceAll('\r\n', '\n');
function replaceOnce(source, marker, replacement) {
  if (source.split(marker).length !== 2) throw new Error('Upstream changed: ' + marker);
  return source.replace(marker, () => replacement);
}
const include = '#include "eaststar-mod-warning.inl"';
manager = replaceOnce(manager, include, include + '\n#include "eaststar-server-mods.inl"');
const classic = '// get mod directories';
manager = replaceOnce(manager, classic, 'EastStarCollectServerMods(modDirs);\n\t' + classic);
const scan = 'if (fs::exists(dir.path() / "mod.json"))\n\t\t\t\tmodDirs.push_back(dir.path());';
manager = replaceOnce(manager, scan, scan.replace('if (', 'if (!EastStarLegacyMod(dir.path()) && '));
const reset = 'void ModManager::ExportModsConfigurationToFile()\n{\n\tm_EnabledModsCfg.SetObject();';
manager = replaceOnce(manager, 'if (!m_bHasEnabledModsCfg)\n\t\tm_EnabledModsCfg.SetObject();', '');
manager = replaceOnce(manager, reset, reset.replace('m_EnabledModsCfg.SetObject();', 'EastStarResetModConfig(m_EnabledModsCfg);'));
writeFileSync(managerFile, manager);
writeFileSync(join(managerDir, 'eaststar-server-mods.inl'),
  'static constexpr const char* eastStarServerNames[] = {' + serverMods.map(name => JSON.stringify(name)).join(', ') + '};\n' +
  readFileSync(join(root, 'native', 'eaststar-server-mods.inl'), 'utf8'));

const releaseFile = join(target, 'nix', 'northstar-release.nix');
const copyMods = '    cp -r ${mods}/* $out/R2Northstar/mods/';
// Route each read-only Nix input directly to its final directory.
writeFileSync(releaseFile, replaceOnce(readFileSync(releaseFile, 'utf8'), copyMods,
  ['    install -d -m 755 $out/R2Northstar/ServerMods',
    '    for mod in ${mods}/*; do',
    '      case "$(basename "$mod")" in',
    '        ' + serverMods.join('|') + ') cp -r "$mod" "$out/R2Northstar/ServerMods/" ;;',
    '        *) cp -r "$mod" "$out/R2Northstar/mods/" ;;',
    '      esac',
    '    done'].join('\n')));
if (verify) {
  console.log(`EastStar patches apply to Northstar ${tag} (${commit}).`);
} else {
  copyFileSync(join(root, 'native', 'eaststar.inl'), join(target, 'launcher', 'primedev', 'masterserver', 'eaststar.inl'));
  copyFileSync(join(root, 'native', 'eaststar-commendations.inl'), join(target, 'launcher', 'primedev', 'masterserver', 'eaststar-commendations.inl'));
  copyFileSync(join(root, 'native', 'eaststar-anticheat.inl'), join(target, 'launcher', 'primedev', 'masterserver', 'eaststar-anticheat.inl'));
  copyFileSync(join(root, 'native', 'eaststar-dedicated-tui.inl'), join(target, 'launcher', 'primedev', 'dedicated', 'eaststar-dedicated-tui.inl'));
  copyFileSync(join(root, 'native', 'eaststar-install.h'), join(target, 'launcher', 'primedev', 'config', 'eaststar-install.h'));
  copyFileSync(join(root, 'native', 'eaststar-friends.inl'), join(target, 'launcher', 'primedev', 'masterserver', 'eaststar-friends.inl'));
  for (const file of ['eaststar-balance-scan.h', 'eaststar-mod-warning.inl'])
    copyFileSync(join(root, 'native', file), join(target, 'launcher', 'primedev', 'mods', file));
  copyFileSync(join(root, 'native', 'eaststar-parties.inl'), join(target, 'launcher', 'primedev', 'scripts', 'client', 'eaststar-parties.inl'));
  const serverModDir = join(target, 'mods', 'Northstar.CustomServers');
  const serverScripts = join(serverModDir, 'mod', 'scripts', 'vscripts');
  for (const file of ['eaststar_map_pool.nut', 'eaststar_server_fallbacks.nut']) {
    copyFileSync(join(root, 'native', file), join(serverScripts, file));
  }
  const serverManifest = join(serverModDir, 'mod.json');
  const serverMod = JSON.parse(readFileSync(serverManifest, 'utf8'));
  serverMod.Dependencies = {
    ...serverMod.Dependencies,
    HAS_EASTSTAR_LOW_TPS_RESTART: 'EastStar.LowTpsRestart',
    HAS_EASTSTAR_ANTICHEAT: 'EastStar.AntiCheat'
  };
  serverMod.ConVars.push(
    { Name: 'ns_eaststar_mode', DefaultValue: '' },
    { Name: 'ns_eaststar_map_pool', DefaultValue: '' },
    { Name: 'ns_eaststar_map_pool_enabled', DefaultValue: '0' },
    { Name: 'ns_eaststar_vote_skip', DefaultValue: '1' },
    { Name: 'ns_eaststar_map_mod_active', DefaultValue: '0' }
  );
  serverMod.Scripts.push({
    Path: 'eaststar_server_fallbacks.nut', RunOn: 'SERVER && MP'
  }, {
    Path: 'eaststar_map_pool.nut',
    RunOn: '( CLIENT || SERVER ) && MP',
    ServerCallback: { After: 'EastStarMapPool_Init' }
  });
  writeFileSync(serverManifest, JSON.stringify(serverMod, null, '\t') + '\n');
  const vguiDir = join(target, 'mods', 'Northstar.Client', 'mod', 'materials', 'vgui');
  mkdirSync(vguiDir, { recursive: true });
  copyFileSync(join(root, 'native', 'eaststar_welcome.vtf'), join(vguiDir, 'eaststar_welcome.vtf'));
  const clientMod = join(target, 'mods', 'Northstar.Client', 'mod');
  copyFileSync(join(root, 'native', 'eaststar_title.menu'), join(clientMod, 'resource', 'ui', 'menus', 'eaststar_title.menu'));
  copyFileSync(join(root, 'native', 'menu_eaststar_title.nut'), join(clientMod, 'scripts', 'vscripts', 'ui', 'menu_eaststar_title.nut'));
  copyFileSync(join(root, 'native', 'eaststar_inbox.menu'), join(clientMod, 'resource', 'ui', 'menus', 'eaststar_inbox.menu'));
  copyFileSync(join(root, 'native', 'menu_eaststar_inbox.nut'), join(clientMod, 'scripts', 'vscripts', 'ui', 'menu_eaststar_inbox.nut'));
  copyFileSync(join(root, 'native', 'eaststar_friends.menu'), join(clientMod, 'resource', 'ui', 'menus', 'eaststar_friends.menu'));
  copyFileSync(join(root, 'native', 'menu_eaststar_friends.nut'), join(clientMod, 'scripts', 'vscripts', 'ui', 'menu_eaststar_friends.nut'));
  copyFileSync(join(root, 'native', 'eaststar_team_switch_client.nut'), join(clientMod, 'scripts', 'vscripts', 'eaststar_team_switch_client.nut'));
  const clientManifest = join(target, 'mods', 'Northstar.Client', 'mod.json');
  const client = JSON.parse(readFileSync(clientManifest, 'utf8'));
  client.Scripts.push({ Path: 'eaststar_team_switch_client.nut', RunOn: 'CLIENT && MP && !LOBBY' });
  client.Scripts.push({ Path: 'ui/menu_eaststar_friends.nut', RunOn: 'UI' });
  client.Scripts.push({ Path: 'ui/menu_eaststar_inbox.nut', RunOn: 'UI' });
  writeFileSync(clientManifest, JSON.stringify(client, null, '\t') + '\n');
  const customMod = join(target, 'mods', 'Northstar.Custom');
  const customManifest = join(customMod, 'mod.json');
  const custom = JSON.parse(readFileSync(customManifest, 'utf8'));
  custom.ConVars.push(
    { Name: 'ns_eaststar_show_tps', DefaultValue: '1', Flags: 'ARCHIVE_PLAYERPROFILE' },
    { Name: 'ns_eaststar_report', DefaultValue: '1' }
  );
  custom.Scripts.push({
    Path: 'eaststar_commend.nut',
    RunOn: '( CLIENT || SERVER ) && MP && !LOBBY',
    ClientCallback: { After: 'EastStarCommendClient_Init' },
    ServerCallback: { After: 'EastStarCommendServer_Init' }
  }, {
    Path: 'eaststar_scoreboard_tps.nut',
    RunOn: 'CLIENT && MP && !LOBBY',
    ClientCallback: { After: 'EastStarTpsClient_Init' }
  }, {
    Path: 'eaststar_player_report.nut',
    RunOn: '( CLIENT || SERVER ) && MP && !LOBBY',
    ServerCallback: { After: 'EastStarReport_Init' }
  });
  writeFileSync(customManifest, JSON.stringify(custom, null, '\t') + '\n');
  for (const file of ['eaststar_commend.nut', 'eaststar_scoreboard_tps.nut', 'eaststar_player_report.nut']) {
    copyFileSync(join(root, 'native', file), join(customMod, 'mod', 'scripts', 'vscripts', file));
  }
  const scoreboard = join(customMod, 'keyvalues', 'resource', 'ui');
  mkdirSync(scoreboard, { recursive: true });
  copyFileSync(join(root, 'native', 'eaststar_scoreboard_tps.res'), join(scoreboard, 'hudscoreboard.res'));
  for (const name of serverMods) {
    const source = join(root, 'mods', name);
    const manifest = JSON.parse(readFileSync(join(source, 'mod.json'), 'utf8'));
    if (!/^EastStar\.[A-Za-z0-9]+$/.test(name) || manifest.Name !== name || manifest.RequiredOnClient !== false) {
      throw new Error('Invalid server mod: ' + name);
    }
    cpSync(source, join(target, 'mods', name), { recursive: true });
  }
  const simplified = 'EastStar.SimplifiedChinese';
  cpSync(join(root, 'native', simplified), join(target, 'mods', simplified), { recursive: true });
  const modsBuild = join(target, 'nix', 'mods.nix');
  const modsSource = readFileSync(modsBuild, 'utf8');
  const modInput = '      ../mods/Northstar.Client';
  if (!modsSource.includes(modInput)) throw new Error('Northstar mod package inputs changed');
  const modInputs = [simplified, ...serverMods].map(name => '      ../mods/' + name);
  writeFileSync(modsBuild, modsSource.replace(modInput, [modInput, ...modInputs].join('\n')));
  copyFileSync(join(root, 'native', 'eaststar_client.ico'), join(target, 'launcher', 'primedev', 'primelauncher', 'eaststar_client.ico'));
  copyFileSync(join(root, 'native', 'eaststar_client.cpp'), join(target, 'launcher', 'primedev', 'primelauncher', 'eaststar_client.cpp'));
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
