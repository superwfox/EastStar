import { test } from 'node:test';
import { execFileSync } from 'node:child_process';
import { mkdtempSync, rmSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import { fileURLToPath } from 'node:url';

test('native balance scanner flags projection, tracking, outlines and ignorez but allows simple HUDs', () => {
  const cwd = mkdtempSync(join(tmpdir(), 'eaststar-scan-'));
  const source = fileURLToPath(new URL('./balance-scan.cpp', import.meta.url));
  try {
    if (process.platform === 'win32') {
      if (process.env.VCToolsInstallDir) {
        execFileSync('cl.exe', ['/nologo', '/std:c++20', '/EHsc', source, '/Fe:scan.exe'], { cwd });
      } else {
        const vswhere = join(process.env['ProgramFiles(x86)'], 'Microsoft Visual Studio', 'Installer', 'vswhere.exe');
        const root = execFileSync(vswhere, ['-latest', '-products', '*', '-requires',
          'Microsoft.VisualStudio.Component.VC.Tools.x86.x64', '-property', 'installationPath'], { encoding: 'utf8' }).trim();
        const setup = join(root, 'VC', 'Auxiliary', 'Build', 'vcvars64.bat');
        execFileSync('cmd.exe', ['/d', '/s', '/c', 'call "%SCAN_SETUP%" && cl /nologo /std:c++20 /EHsc "%SCAN_SOURCE%" /Fe:scan.exe'],
          { cwd, windowsVerbatimArguments: true, env: { ...process.env, SCAN_SETUP: setup, SCAN_SOURCE: source } });
      }
    } else {
      execFileSync('c++', ['-std=c++20', source, '-o', 'scan'], { cwd });
    }
    execFileSync(join(cwd, process.platform === 'win32' ? 'scan.exe' : 'scan'), [], { cwd });
  } finally {
    rmSync(cwd, { recursive: true, force: true });
  }
});
