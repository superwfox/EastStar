import { execFileSync } from 'node:child_process';
import { validateRegistry } from '../src/registry.mjs';

const [head, actor, maintainer] = process.argv.slice(2);
if (!/^[a-f0-9]{40}$/.test(head ?? '') || !actor || !maintainer) throw new Error('Missing trusted PR metadata');
const git = (...args) => execFileSync('git', args, { encoding: 'utf8' });
const path = 'registry/servers.json';
const previous = validateRegistry(JSON.parse(git('show', `HEAD:${path}`)));
const proposed = validateRegistry(JSON.parse(git('show', `${head}:${path}`)));
if (actor.toLowerCase() !== maintainer.toLowerCase()) {
  const changedFiles = git('diff', '--name-only', 'HEAD', head, '--').trim().split('\n');
  if (changedFiles.length !== 1 || changedFiles[0] !== path) throw new Error('Community submissions may only change the server registry');
  const before = new Map(previous.map(server => [server.id, server]));
  const after = new Map(proposed.map(server => [server.id, server]));
  for (const id of new Set([...before.keys(), ...after.keys()])) {
    const old = before.get(id);
    const entry = after.get(id);
    if (JSON.stringify(old) === JSON.stringify(entry)) continue;
    if ([old, entry].some(s => s && s.owner !== actor.toLowerCase())) throw new Error('A submission cannot edit or assign another owner’s entry');
  }
}
