import { readFileSync } from 'node:fs';
import { join } from 'node:path';

const web = process.env.OG_WEB_ROOT;
const fixtures = join(web, 'scripts/fixtures/example-library');
const { projects } = JSON.parse(readFileSync(join(fixtures, 'library.json'), 'utf8'));
const endpoint = 'http://127.0.0.1:18173/api/collections';
const auth = await fetch(endpoint + '/users/auth-with-password', {
  method: 'POST',
  redirect: 'error',
  headers: { 'Content-Type': 'application/json' },
  body: JSON.stringify({ identity: 'preview@example.test', password: process.env.PREVIEW_PASSWORD }),
});
if (!auth.ok) throw Error('Local sample login failed');
const { token, record } = await auth.json();
if (record.id !== 'localuser000001') throw Error('Unexpected sample user');
const headers = { Authorization: token };
for (let i = 0; i < 90; i++) {
  const project = projects[i % projects.length];
  const id = 'previewkit' + String(i).padStart(5, '0');
  const url = endpoint + '/projects/records';
  const existing = await fetch(url + '/' + id, { headers, redirect: 'error' });
  if (existing.ok) continue;
  if (existing.status !== 404) throw Error('Could not check sample project');
  const body = new FormData();
  for (const [key, value] of Object.entries({
    id, user: record.id, title: project.title + ' · ' + (i + 1), status: project.status,
    kit_category: 'full', drill_shape: 'round', width: 40, height: 50,
    source_url: project.source_url, general_notes: 'Sample photo by ' + project.credit,
  })) body.set(key, value);
  body.set('image', new Blob([readFileSync(join(fixtures, project.image))], { type: 'image/jpeg' }), 'cover.jpg');
  const result = await fetch(url, { method: 'POST', headers, body, redirect: 'error' });
  if (!result.ok) throw Error('Sample project ' + i + ' failed with HTTP ' + result.status);
}
console.log('90 extra sample projects ready');
