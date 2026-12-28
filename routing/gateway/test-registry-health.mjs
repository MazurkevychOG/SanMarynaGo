import test from 'node:test';
import assert from 'node:assert/strict';
import { checkRegistryHealth } from './check-registry-health.mjs';

test('empty registry is not ready', async () => {
  const result = await checkRegistryHealth({ regions: [], crossRegion: null });
  assert.equal(result.status, 'not_ready');
});

test('backend without health coordinate is explicitly skipped and not ready', async () => {
  const result = await checkRegistryHealth({ regions: [{ id: 'region-a', baseUrl: 'https://router.invalid' }] });
  assert.equal(result.status, 'not_ready');
  assert.equal(result.backends[0].status, 'skipped');
});

test('healthy OSRM nearest endpoint passes', async () => {
  const server = await import('node:http').then(({ default: http }) => http.createServer((req, res) => {
    res.writeHead(200, { 'content-type': 'application/json' });
    res.end(JSON.stringify({ code: 'Ok', waypoints: [{ location: [13, 43] }] }));
  }));
  await new Promise(resolve => server.listen(0, '127.0.0.1', resolve));
  try {
    const port = server.address().port;
    const result = await checkRegistryHealth({ regions: [{ id: 'region-a', baseUrl: `http://127.0.0.1:${port}`, healthCheckCoordinate: [13, 43] }] });
    assert.equal(result.status, 'ready');
    assert.equal(result.backends[0].status, 'passed');
  } finally { await new Promise(resolve => server.close(resolve)); }
});

test('unreachable backend is not ready', async () => {
  const result = await checkRegistryHealth({ regions: [{ id: 'region-a', baseUrl: 'http://127.0.0.1:1', healthCheckCoordinate: [13, 43] }] }, { timeoutMs: 250 });
  assert.equal(result.status, 'not_ready');
  assert.equal(result.backends[0].status, 'failed');
});
