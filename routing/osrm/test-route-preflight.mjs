import test from 'node:test';
import assert from 'node:assert/strict';
import { spawnSync } from 'node:child_process';
import { fileURLToPath } from 'node:url';
import { dirname, resolve } from 'node:path';

const root = resolve(dirname(fileURLToPath(import.meta.url)), '..', '..');
const script = resolve(root, 'routing/osrm/test-route.sh');

test('direct route smoke test rejects out-of-range coordinates before network access', () => {
  const result = spawnSync('bash', [script], {
    encoding: 'utf8',
    env: {
      ...process.env,
      OSRM_TEST_COORDINATES: '181,40;19.5,40.47',
      OSRM_BASE_URL: 'http://127.0.0.1:1'
    }
  });
  assert.equal(result.status, 2, result.stderr || result.stdout);
  assert.match(result.stderr, /outside valid longitude\/latitude ranges/);
  assert.doesNotMatch(result.stdout, /Checking OSRM route service/);
});
