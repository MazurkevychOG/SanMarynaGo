import test from 'node:test';
import assert from 'node:assert/strict';
import { probeRoutingBackend } from './server.mjs';

test('backend without health coordinate is skipped', async () => {
  const result = await probeRoutingBackend({ id: 'region-a', baseUrl: 'https://router.invalid' });
  assert.equal(result.status, 'skipped');
});

test('valid OSRM nearest response marks backend healthy', async () => {
  let requestedUrl = '';
  const fakeFetch = async url => {
    requestedUrl = String(url);
    return new Response(JSON.stringify({ code: 'Ok', waypoints: [{ location: [13, 43] }] }), {
      status: 200, headers: { 'content-type': 'application/json' }
    });
  };
  const result = await probeRoutingBackend({
    id: 'region-a', baseUrl: 'https://router.example.net', healthCheckCoordinate: [13, 43]
  }, fakeFetch);
  assert.equal(result.status, 'passed');
  assert.match(requestedUrl, /nearest\/v1\/driving\/13,43\?number=1/);
});

test('HTTP error and malformed OSRM response fail readiness', async () => {
  const backend = { id: 'region-a', baseUrl: 'https://router.example.net', healthCheckCoordinate: [13, 43] };
  assert.equal((await probeRoutingBackend(backend, async () => new Response('', { status: 503 }))).status, 'failed');
  assert.equal((await probeRoutingBackend(backend, async () => new Response('{"code":"NoSegment"}'))).status, 'failed');
});

test('timeout is reported without exposing backend details', async () => {
  const backend = { id: 'region-a', baseUrl: 'https://router.example.net', healthCheckCoordinate: [13, 43] };
  const result = await probeRoutingBackend(backend, (_url, { signal }) => new Promise((resolve, reject) => {
    signal.addEventListener('abort', () => reject(new Error('aborted')), { once: true });
  }), 10);
  assert.equal(result.status, 'failed');
  assert.equal(result.reason, 'timeout');
});
