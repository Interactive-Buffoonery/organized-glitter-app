import { pathToFileURL } from 'node:url';
import { randomBytes } from 'node:crypto';
import { readFileSync, mkdirSync, writeFileSync } from 'node:fs';
import { execFileSync } from 'node:child_process';

const root = new URL('../../ios/Bridge/', import.meta.url);
const settings = new URL('relay/', pathToFileURL(process.env.GLITTER_DATA + '/'));
mkdirSync(settings, {recursive: true, mode: 0o700});
const key = new URL('key', settings);
try {
  writeFileSync(key, randomBytes(32).toString('hex'), {flag: 'wx', mode: 0o600});
} catch (error) {
  if (error.code !== 'EEXIST') throw error;
}
const token = readFileSync(key, 'utf8');
if (!/^[a-f0-9]{64}$/.test(token)) throw Error('Invalid local preview key');
const phone = process.env.PREVIEW_DEVICE === '1';
let origin = 'http://127.0.0.1:18174';
if (phone) {
  const status = JSON.parse(execFileSync('tailscale', ['status','--json'], {encoding:'utf8'}));
  const host = status.Self.DNSName.replace(/\.$/, '');
  if (!/^[a-z0-9.-]+\.ts\.net$/.test(host)) throw Error('Missing Tailscale DNS name');
  origin = 'https://' + host + ':8443';
}
const source = name => readFileSync(new URL(name, root), 'utf8');
const revision = process.env.GLITTER_REVISION || '';
if (revision && !/^[a-f0-9]{12}(-[a-f0-9]{12})?$/.test(revision)) throw Error('Invalid build revision');
console.log(source('CapacitorView.swift'));
console.log('#if DEBUG');
console.log(phone ? '#if targetEnvironment(simulator)' : '#if !targetEnvironment(simulator)');
console.log('#error("Use phone.sh for a device and bundle.sh for the simulator")\n#endif');
console.log('private let reportEndpoint = "' + origin + '/feedback"');
console.log('private let reportKey = "' + token + '"');
console.log('private let previewBuild = "' + (phone ? 'dev' : 'samples') + '-' + (revision ? revision + '-' : '') + Date.now() + '"');
console.log(source('Markup.swift'));
console.log('#endif');
