import test from 'node:test';
import assert from 'node:assert/strict';
import { parseRoutePath, selectRoutingBackend, probeRoutingBackend } from './server.mjs';

const registry = {
  regions: [
    { id: 'country-a', baseUrl: 'https://router-a.example', bounds: [10, 40, 20, 50] },
    { id: 'country-a-city', baseUrl: 'https://router-city.example', bounds: [12, 42, 14, 44] },
    { id: 'country-b', baseUrl: 'https://router-b.example', bounds: [20, 40, 30, 50] }
  ],
  crossRegion: { id: 'continent', baseUrl: 'https://router-continent.example', bounds: [0, 30, 40, 60] }
};

test('parses globally valid OSRM coordinates', () => {
  assert.deepEqual(parseRoutePath('/route/v1/driving/13.4,42.1;151.2,-33.8'), [[13.4,42.1],[151.2,-33.8]]);
});

test('rejects malformed and out-of-range route coordinates', () => {
  assert.equal(parseRoutePath('/route/v1/driving/181,0;0,0'), null);
  assert.equal(parseRoutePath('/route/v1/walking/0,0;1,1'), null);
  assert.equal(parseRoutePath('/route/v1/driving/0,0'), null);
});

test('chooses the smallest matching regional graph for both endpoints', () => {
  const backend = selectRoutingBackend([[13,43],[13.5,43.5]], registry);
  assert.equal(backend.id, 'country-a-city');
  assert.equal(backend.selection, 'regional');
});

test('uses the connected cross-region graph when no single regional graph covers both endpoints', () => {
  const backend = selectRoutingBackend([[15,45],[25,45]], registry);
  assert.equal(backend.id, 'continent');
  assert.equal(backend.selection, 'cross-region');
});

test('does not stitch independent regional graphs when no connected graph covers the trip', () => {
  const backend = selectRoutingBackend([[15,45],[25,45]], { regions: registry.regions, crossRegion: null });
  assert.equal(backend, null);
});

test('does not select disabled or invalid regional entries', () => {
  const backend = selectRoutingBackend([[13,43],[13.5,43.5]], {
    regions: [{ ...registry.regions[0], enabled: false }, { id: 'bad', baseUrl: 'http://unsafe', bounds: [0,0,1,1] }]
  });
  assert.equal(backend, null);
});

test('health probe preserves a path prefix in a public OSRM base URL', async () => {
  let requestedUrl;
  const result = await probeRoutingBackend(
    { id: 'albania', baseUrl: 'https://routing.example.net/osrm/albania', healthCheckCoordinate: [19.5, 40.4] },
    async url => {
      requestedUrl = new URL(url);
      return { ok: true, json: async () => ({ code: 'Ok', waypoints: [{}] }) };
    }
  );
  assert.equal(requestedUrl.pathname, '/osrm/albania/nearest/v1/driving/19.5,40.4');
  assert.equal(result.status, 'passed');
});
