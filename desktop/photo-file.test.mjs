import assert from 'node:assert/strict';
import test from 'node:test';
import { mkdtemp, writeFile, truncate, rm } from 'node:fs/promises';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import { readPhoto } from './photo-file.mjs';

test('only send the chosen image name and bounded contents to the editor', async t => {
  const dir = await mkdtemp(join(tmpdir(), 'glitter-photo-'));
  t.after(() => rm(dir, { recursive: true }));
  const path = join(dir, 'kit.JPG');
  const bytes = Buffer.from([0xff, 0xd8, 0xff, 0xd9]);
  await writeFile(path, bytes);
  assert.deepEqual(await readPhoto(path), { name: 'kit.JPG', type: 'image/jpeg', bytes });
  await truncate(path, 50 * 1024 * 1024 + 1);
  await assert.rejects(readPhoto(path), /size/);
  await assert.rejects(readPhoto(join(dir, 'backup.zip')), /format/);
});
