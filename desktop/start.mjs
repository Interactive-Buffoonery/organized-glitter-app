import { execFileSync, spawn } from 'node:child_process';
import { mkdirSync } from 'node:fs';
import electron from 'electron';

if (process.platform === 'darwin') {
  mkdirSync('.tmp', { recursive: true });
  execFileSync('xcrun', ['swiftc', '-parse-as-library', 'Photos.swift', '-o', '.tmp/Photos'], {
    stdio: 'inherit',
  });
}

const env = { ...process.env };
delete env.ELECTRON_RUN_AS_NODE;
const child = spawn(electron, ['main.mjs'], { env, stdio: 'inherit' });
child.on('exit', code => {
  process.exitCode = code ?? 1;
});
