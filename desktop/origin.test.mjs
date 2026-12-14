import assert from 'node:assert/strict';
import test from 'node:test';
import { isAppUrl } from './origin.mjs';

test('only the local desktop app can request native photos', () => {
  assert.equal(isAppUrl('http://127.0.0.1:5173/projects/123'), true);
  for (const url of [
    'http://127.0.0.1:5174/',
    'http://127.0.0.1:5173@other.example/',
    'https://other.example/',
    'blob:http://127.0.0.1:5173/example',
    'about:blank',
  ]) {
    assert.equal(isAppUrl(url), false, url);
  }
});
