import test from 'node:test';
import assert from 'node:assert/strict';
import { parseRoutePath, selectRoutingBackend, analyzeRouteCoverage, probeRoutingBackend, createGatewayServer } from './server.mjs';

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

test('parses URL-encoded OSRM coordinate separators', () => {
  assert.deepEqual(parseRoutePath('/route/v1/driving/13.4,42.1%3B151.2,-33.8'), [[13.4,42.1],[151.2,-33.8]]);
});

test('rejects malformed and out-of-range route coordinates', () => {
  assert.equal(parseRoutePath('/route/v1/driving/181,0;0,0'), null);
  assert.equal(parseRoutePath('/route/v1/driving/,0;1,1'), null);
  assert.equal(parseRoutePath('/route/v1/driving/0, ;1,1'), null);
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

test('coverage analysis explains when one regional graph is sufficient', () => {
  const analysis = analyzeRouteCoverage([[13,43],[13.5,43.5]], registry);
  assert.equal(analysis.covered, true);
  assert.equal(analysis.selection, 'regional');
  assert.equal(analysis.selectedBackend, 'country-a-city');
  assert.deepEqual(analysis.regionalCandidates, ['country-a-city', 'country-a']);
  assert.equal(analysis.crossRegionCandidate, 'continent');
  assert.equal(analysis.reason, 'single_regional_graph_covers_all_coordinates');
});

test('coverage analysis selects cross-region only when no single region covers the trip', () => {
  const analysis = analyzeRouteCoverage([[15,45],[25,45]], registry);
  assert.equal(analysis.covered, true);
  assert.equal(analysis.selection, 'cross-region');
  assert.equal(analysis.selectedBackend, 'continent');
  assert.equal(analysis.reason, 'trip_spans_regional_graphs_or_lies_outside_them');
});

test('coverage analysis reports uncovered trips without stitching regional graphs', () => {
  const analysis = analyzeRouteCoverage([[15,45],[25,45]], { regions: registry.regions, crossRegion: null });
  assert.equal(analysis.covered, false);
  assert.equal(analysis.selection, null);
  assert.equal(analysis.reason, 'no_single_connected_graph_covers_all_coordinates');
});

test('coverage analysis rejects malformed coordinates', () => {
  assert.equal(analyzeRouteCoverage([[0,0]], registry).reason, 'invalid_coordinates');
  assert.equal(analyzeRouteCoverage([[181,0],[0,0]], registry).reason, 'invalid_coordinates');
});

test('regional ranking accounts for antimeridian-crossing bounds', () => {
  const antimeridianRegistry = { regions: [
    { id: 'wide', baseUrl: 'https://wide.example.net', bounds: [-180,-10,180,10] },
    { id: 'dateline', baseUrl: 'https://dateline.example.net', bounds: [170,-10,-170,10] }
  ] };
  const result = selectRoutingBackend([[175,0],[-175,0]], antimeridianRegistry);
  assert.equal(result.id, 'dateline');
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


test('emits request IDs and exposes privacy-safe metrics only with a bearer token', async t => {
  const server = createGatewayServer({
    registry: { regions: [{ id: 'test-region', baseUrl: 'https://router.example', bounds: [0, 0, 5, 5] }] },
    metricsToken: 'test-secret',
    fetchImpl: async () => ({
      ok: true, status: 200,
      headers: { get: () => 'application/json' },
      text: async () => JSON.stringify({ code: 'Ok', routes: [{ distance: 1234, duration: 456 }] })
    })
  });
  await new Promise(resolve => server.listen(0, '127.0.0.1', resolve));
  t.after(() => new Promise(resolve => server.close(resolve)));
  const base = 'http://127.0.0.1:' + server.address().port;
  const route = await fetch(base + '/route/v1/driving/1,1;2,2');
  assert.equal(route.status, 200);
  assert.match(route.headers.get('x-request-id'), /^[0-9a-f-]{36}$/);
  assert.equal((await route.json()).code, 'Ok');

  const coverage = await fetch(base + '/v1/coverage?coordinates=1,1;2,2');
  assert.equal(coverage.status, 200);
  const coverageBody = await coverage.json();
  assert.equal(coverageBody.selection, 'regional');
  assert.equal(coverageBody.selectedBackend, 'test-region');
  const invalidCoverage = await fetch(base + '/v1/coverage?coordinates=181,1;2,2');
  assert.equal(invalidCoverage.status, 400);

  const denied = await fetch(base + '/internal/metrics');
  assert.equal(denied.status, 401);
  const metrics = await fetch(base + '/internal/metrics', { headers: { Authorization: 'Bearer test-secret' } });
  assert.equal(metrics.status, 200);
  const body = await metrics.text();
  assert.match(body, /sanmarynago_gateway_http_requests_total/);
  assert.match(body, /backend="test-region",result="success"/);
  assert.match(body, /sanmarynago_gateway_route_duration_ms_count 1/);
  assert.doesNotMatch(body, /1,1;2,2/);
});


test('periodically exposes sanitized backend health and cached readiness', async t => {
  const server = createGatewayServer({
    registry: {
      regions: [{
        id: 'test-region',
        baseUrl: 'https://private-router.example/internal/osrm',
        bounds: [0, 0, 5, 5],
        healthCheckCoordinate: [1, 1]
      }],
      crossRegion: null
    },
    healthCheckIntervalMs: 60_000,
    fetchImpl: async url => {
      assert.match(String(url), /nearest\/v1\/driving\/1,1/);
      return new Response(JSON.stringify({ code: 'Ok', waypoints: [{}] }), {
        status: 200, headers: { 'content-type': 'application/json' }
      });
    }
  });
  await new Promise(resolve => server.listen(0, '127.0.0.1', resolve));
  t.after(() => new Promise(resolve => server.close(resolve)));
  const base = 'http://127.0.0.1:' + server.address().port;

  let health;
  for (let attempt = 0; attempt < 20; attempt += 1) {
    const response = await fetch(base + '/v1/backends/health');
    health = await response.json();
    if (health.backends[0]?.status === 'passed') break;
    await new Promise(resolve => setTimeout(resolve, 10));
  }
  assert.equal(health.status, 'healthy');
  assert.equal(health.backends[0].id, 'test-region');
  assert.equal(health.backends[0].kind, 'regional');
  assert.equal(health.backends[0].status, 'passed');
  assert.ok(health.backends[0].checkedAt);
  assert.doesNotMatch(JSON.stringify(health), /private-router|healthCheckCoordinate|1,1/);

  const ready = await fetch(base + '/ready');
  assert.equal(ready.status, 200);
  assert.equal((await ready.json()).status, 'ready');
});


test('sends one outage alert and one recovery alert on backend health transitions', async t => {
  let probes = 0;
  const alerts = [];
  const server = createGatewayServer({
    registry: {
      regions: [{
        id: 'transition-region',
        baseUrl: 'https://private-router.example',
        bounds: [0, 0, 5, 5],
        healthCheckCoordinate: [1, 1]
      }],
      crossRegion: null
    },
    healthCheckIntervalMs: 1000,
    healthProbeTimeoutMs: 100,
    healthAlertWebhookUrl: 'https://alerts.example/webhook',
    fetchImpl: async () => {
      probes += 1;
      if (probes === 1) return new Response('unavailable', { status: 503 });
      return new Response(JSON.stringify({ code: 'Ok', waypoints: [{}] }), {
        status: 200, headers: { 'content-type': 'application/json' }
      });
    },
    healthAlertFetchImpl: async (url, options) => {
      assert.equal(String(url), 'https://alerts.example/webhook');
      alerts.push(JSON.parse(options.body));
      return new Response(null, { status: 204 });
    }
  });
  await new Promise(resolve => server.listen(0, '127.0.0.1', resolve));
  t.after(() => new Promise(resolve => server.close(resolve)));
  const base = 'http://127.0.0.1:' + server.address().port;

  for (let attempt = 0; attempt < 30 && alerts.length < 2; attempt += 1) {
    await new Promise(resolve => setTimeout(resolve, 100));
  }
  assert.equal(probes, 2);
  assert.equal(alerts.length, 2);
  assert.deepEqual(alerts.map(item => item.event), [
    'routing_backend_unavailable',
    'routing_backend_recovered'
  ]);
  assert.equal(alerts[0].backendId, 'transition-region');
  assert.equal(alerts[0].status, 'failed');
  assert.equal(alerts[1].previousStatus, 'failed');
  assert.equal(alerts[1].status, 'passed');
  assert.doesNotMatch(JSON.stringify(alerts), /private-router|healthCheckCoordinate|1,1/);
});

test('rate limits public coverage diagnostics by client IP', async t => {
  const server = createGatewayServer({
    registry: { regions: [{ id: 'test-region', baseUrl: 'https://router.example', bounds: [0, 0, 5, 5] }] },
    rateLimit: 1
  });
  await new Promise(resolve => server.listen(0, '127.0.0.1', resolve));
  t.after(() => new Promise(resolve => server.close(resolve)));
  const url = 'http://127.0.0.1:' + server.address().port + '/v1/coverage?coordinates=1,1;2,2';
  const first = await fetch(url);
  const second = await fetch(url);
  assert.equal(first.status, 200);
  assert.equal(second.status, 429);
  assert.equal((await second.json()).code, 'RateLimited');
});


test('fails over to a covering cross-region backend on regional transport failure', async t => {
  let calls = 0;
  const server = createGatewayServer({
    registry: {
      regions: [{ id: 'region-a', baseUrl: 'https://regional.example', bounds: [0, 0, 10, 10] }],
      crossRegion: { id: 'global-graph', baseUrl: 'https://global.example', bounds: [-10, -10, 20, 20] }
    },
    fetchImpl: async url => {
      calls += 1;
      if (String(url).startsWith('https://regional.example/')) throw new Error('regional backend offline');
      return new Response(JSON.stringify({ code: 'Ok', routes: [{ distance: 1000, duration: 120 }] }), {
        status: 200, headers: { 'content-type': 'application/json' }
      });
    }
  });
  await new Promise(resolve => server.listen(0, '127.0.0.1', resolve));
  t.after(() => new Promise(resolve => server.close(resolve)));
  const response = await fetch('http://127.0.0.1:' + server.address().port + '/route/v1/driving/1,1;2,2');
  assert.equal(response.status, 200);
  assert.equal(response.headers.get('x-routing-backend'), 'global-graph');
  assert.equal(response.headers.get('x-routing-selection'), 'cross-region');
  assert.equal((await response.json()).code, 'Ok');
  assert.equal(calls, 2);
});


test('opens a regional circuit after repeated transport failures and routes directly through cross-region', async t => {
  let regionalCalls = 0, globalCalls = 0;
  const server = createGatewayServer({
    registry: {
      regions: [{ id: 'region-a', baseUrl: 'https://regional.example', bounds: [0, 0, 10, 10] }],
      crossRegion: { id: 'global-graph', baseUrl: 'https://global.example', bounds: [-10, -10, 20, 20] }
    },
    circuitFailureThreshold: 2,
    circuitCooldownMs: 30_000,
    fetchImpl: async url => {
      if (String(url).startsWith('https://regional.example/')) {
        regionalCalls += 1;
        throw new Error('regional backend offline');
      }
      globalCalls += 1;
      return new Response(JSON.stringify({ code: 'Ok', routes: [{ distance: 1000, duration: 120 }] }), {
        status: 200, headers: { 'content-type': 'application/json' }
      });
    }
  });
  await new Promise(resolve => server.listen(0, '127.0.0.1', resolve));
  t.after(() => new Promise(resolve => server.close(resolve)));
  const url = 'http://127.0.0.1:' + server.address().port + '/route/v1/driving/1,1;2,2';

  const first = await fetch(url);
  assert.equal(first.status, 200);
  assert.equal(first.headers.get('x-routing-backend'), 'global-graph');
  const second = await fetch(url);
  assert.equal(second.status, 200);
  assert.equal(second.headers.get('x-routing-backend'), 'global-graph');
  const third = await fetch(url);
  assert.equal(third.status, 200);
  assert.equal(third.headers.get('x-routing-backend'), 'global-graph');

  assert.equal(regionalCalls, 2);
  assert.equal(globalCalls, 3);
});

test('does not fail over when regional OSRM returns an application-level no-route result', async t => {
  let calls = 0;
  const server = createGatewayServer({
    registry: {
      regions: [{ id: 'region-a', baseUrl: 'https://regional.example', bounds: [0, 0, 10, 10] }],
      crossRegion: { id: 'global-graph', baseUrl: 'https://global.example', bounds: [-10, -10, 20, 20] }
    },
    fetchImpl: async () => {
      calls += 1;
      return new Response(JSON.stringify({ code: 'NoRoute', message: 'No route found' }), {
        status: 200, headers: { 'content-type': 'application/json' }
      });
    }
  });
  await new Promise(resolve => server.listen(0, '127.0.0.1', resolve));
  t.after(() => new Promise(resolve => server.close(resolve)));
  const response = await fetch('http://127.0.0.1:' + server.address().port + '/route/v1/driving/1,1;2,2');
  assert.equal(response.status, 200);
  assert.equal(response.headers.get('x-routing-backend'), 'region-a');
  assert.equal((await response.json()).code, 'NoRoute');
  assert.equal(calls, 1);
});
