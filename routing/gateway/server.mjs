import http from 'node:http';
import { randomUUID, timingSafeEqual } from 'node:crypto';
import { watch } from 'node:fs';
import { readFile } from 'node:fs/promises';
import { dirname, basename, resolve } from 'node:path';
import { pathToFileURL } from 'node:url';
import { validateRegistry } from './validate-registry.mjs';

const DEFAULT_CONFIG_URL = new URL('./regions.json', import.meta.url);
const ALLOWED_QUERY = new Set(['alternatives','overview','geometries','steps','annotations','continue_straight','exclude','radiuses','bearings','approaches','hints','waypoints','generate_hints','skip_waypoints','snapping','number']);

export function parseRoutePath(pathname) {
  const match = pathname.match(/^\/route\/v1\/driving\/([^/]+)$/);
  if (!match) return null;
  let coordinatePath;
  try { coordinatePath = decodeURIComponent(match[1]); } catch { return null; }
  const pairs = coordinatePath.split(';');
  if (pairs.length < 2 || pairs.length > 100) return null;
  const coordinates = pairs.map(pair => {
    const parts = pair.split(',');
    if (parts.length !== 2 || parts.some(part => part.trim() === '')) return null;
    const lon = Number(parts[0]), lat = Number(parts[1]);
    if (!Number.isFinite(lon) || !Number.isFinite(lat) || lon < -180 || lon > 180 || lat < -90 || lat > 90) return null;
    return [lon, lat];
  });
  return coordinates.some(point => !point) ? null : coordinates;
}

function contains(bounds, point) {
  const [west, south, east, north] = bounds;
  const [lon, lat] = point;
  // Support antimeridian-crossing bounding boxes.
  const insideLongitude = west <= east ? lon >= west && lon <= east : lon >= west || lon <= east;
  return insideLongitude && lat >= south && lat <= north;
}

function validBackend(backend) {
  if (!backend || typeof backend.baseUrl !== 'string' || !/^https:\/\//i.test(backend.baseUrl)) return false;
  if (!Array.isArray(backend.bounds) || backend.bounds.length !== 4 || !backend.bounds.every(Number.isFinite)) return false;
  const [west, south, east, north] = backend.bounds;
  return west >= -180 && west <= 180 && east >= -180 && east <= 180 &&
    south >= -90 && south <= 90 && north >= -90 && north <= 90 && south <= north;
}

function geographicBoundsArea(bounds) {
  const [west, south, east, north] = bounds;
  const longitudeWidth = west <= east ? east - west : 360 - west + east;
  const latitudeHeight = Math.sin(north * Math.PI / 180) - Math.sin(south * Math.PI / 180);
  return longitudeWidth * Math.max(0, latitudeHeight);
}

export function analyzeRouteCoverage(coordinates, registry) {
  if (!Array.isArray(coordinates) || coordinates.length < 2 ||
      coordinates.some(point => !Array.isArray(point) || point.length !== 2 ||
        !point.every(Number.isFinite) || point[0] < -180 || point[0] > 180 || point[1] < -90 || point[1] > 90)) {
    return { covered: false, selection: null, reason: 'invalid_coordinates', regionalCandidates: [], crossRegionCandidate: null };
  }
  const regions = Array.isArray(registry?.regions) ? registry.regions : [];
  const regionalCandidates = regions.filter(region =>
    region.enabled !== false && validBackend(region) &&
    coordinates.every(point => contains(region.bounds, point))
  );
  regionalCandidates.sort((a, b) => geographicBoundsArea(a.bounds) - geographicBoundsArea(b.bounds));
  const crossRegion = registry?.crossRegion;
  const crossRegionCandidate = crossRegion && crossRegion.enabled !== false && validBackend(crossRegion) &&
    coordinates.every(point => contains(crossRegion.bounds, point)) ? crossRegion : null;

  if (regionalCandidates.length) {
    const selected = { ...regionalCandidates[0], selection: 'regional' };
    return {
      covered: true,
      selection: 'regional',
      reason: 'single_regional_graph_covers_all_coordinates',
      selectedBackend: selected.id,
      regionalCandidates: regionalCandidates.map(region => region.id),
      crossRegionCandidate: crossRegionCandidate?.id || null
    };
  }
  if (crossRegionCandidate) {
    return {
      covered: true,
      selection: 'cross-region',
      reason: 'trip_spans_regional_graphs_or_lies_outside_them',
      selectedBackend: crossRegionCandidate.id || 'cross-region',
      regionalCandidates: [],
      crossRegionCandidate: crossRegionCandidate.id || 'cross-region'
    };
  }
  return {
    covered: false,
    selection: null,
    reason: 'no_single_connected_graph_covers_all_coordinates',
    regionalCandidates: [],
    crossRegionCandidate: null
  };
}

export function selectRoutingBackend(coordinates, registry) {
  const analysis = analyzeRouteCoverage(coordinates, registry);
  if (!analysis.covered) return null;
  if (analysis.selection === 'regional') {
    const selected = (registry.regions || []).find(region => region.id === analysis.selectedBackend);
    return selected ? { ...selected, selection: 'regional' } : null;
  }
  const selected = registry.crossRegion;
  return selected ? { ...selected, id: selected.id || 'cross-region', selection: 'cross-region' } : null;
}

function json(res, status, payload) {
  const body = JSON.stringify(payload);
  res.writeHead(status, { 'Content-Type': 'application/json; charset=utf-8', 'Cache-Control': 'no-store' });
  res.end(body);
}

function createRateLimiter({ windowMs = 60_000, max = 60 } = {}) {
  const clients = new Map();
  return key => {
    const now = Date.now();
    let entry = clients.get(key);
    if (!entry || now - entry.startedAt >= windowMs) entry = { startedAt: now, count: 0 };
    entry.count += 1;
    clients.set(key, entry);
    if (clients.size > 5000) {
      for (const [client, value] of clients) if (now - value.startedAt >= windowMs) clients.delete(client);
    }
    return entry.count <= max;
  };
}

export async function probeRoutingBackend(backend, fetchImpl = fetch, timeoutMs = 4000) {
  if (!Array.isArray(backend.healthCheckCoordinate) || backend.healthCheckCoordinate.length !== 2) {
    return { id: backend.id, status: 'skipped', reason: 'healthCheckCoordinate is not configured' };
  }
  const [lon, lat] = backend.healthCheckCoordinate;
  const url = new URL('nearest/v1/driving/' + lon + ',' + lat + '?number=1', (backend.baseUrl.endsWith('/') ? backend.baseUrl : backend.baseUrl + '/'));
  const controller = new AbortController();
  const timer = setTimeout(() => controller.abort(), timeoutMs);
  try {
    const response = await fetchImpl(url, { headers: { Accept: 'application/json' }, signal: controller.signal });
    if (!response.ok) return { id: backend.id, status: 'failed', reason: 'HTTP ' + response.status };
    const payload = await response.json();
    if (payload.code !== 'Ok' || !Array.isArray(payload.waypoints) || payload.waypoints.length < 1) return { id: backend.id, status: 'failed', reason: 'Invalid OSRM nearest response' };
    return { id: backend.id, status: 'passed', checkedAt: new Date().toISOString() };
  } catch {
    return { id: backend.id, status: 'failed', reason: controller.signal.aborted ? 'timeout' : 'connection or response error' };
  } finally { clearTimeout(timer); }
}
function prometheusEscape(value) {
  return String(value).replace(/\\\\/g, '\\\\\\\\').replace(/\"/g, '\\\"').replace(/\n/g, '\\n');
}
function metricsResponse(metrics) {
  const lines = ['# HELP sanmarynago_gateway_http_requests_total Total HTTP requests handled by the routing gateway.', '# TYPE sanmarynago_gateway_http_requests_total counter'];
  for (const [key, value] of metrics.http) { const [method, route, status] = key.split('|'); lines.push('sanmarynago_gateway_http_requests_total{method="' + prometheusEscape(method) + '",route="' + prometheusEscape(route) + '",status="' + status + '"} ' + value); }
  lines.push('# HELP sanmarynago_gateway_route_requests_total Total route proxy outcomes by backend.', '# TYPE sanmarynago_gateway_route_requests_total counter');
  for (const [key, value] of metrics.routes) { const [backend, result] = key.split('|'); lines.push('sanmarynago_gateway_route_requests_total{backend="' + prometheusEscape(backend) + '",result="' + result + '"} ' + value); }
  lines.push('# HELP sanmarynago_gateway_route_duration_ms_sum Sum of route request durations in milliseconds.', '# TYPE sanmarynago_gateway_route_duration_ms_sum counter', 'sanmarynago_gateway_route_duration_ms_sum ' + metrics.durationSum, '# HELP sanmarynago_gateway_route_duration_ms_count Number of completed route proxy requests.', '# TYPE sanmarynago_gateway_route_duration_ms_count counter', 'sanmarynago_gateway_route_duration_ms_count ' + metrics.durationCount);
  return lines.join('\n') + '\n';
}
export function createGatewayServer({ registry, allowedOrigins = [], rateLimit = 60, requestTimeoutMs = 12_000, circuitFailureThreshold = 2, circuitCooldownMs = 30_000, healthCheckIntervalMs = 30_000, healthProbeTimeoutMs = 4_000, fetchImpl = fetch, healthAlertFetchImpl = fetch, healthAlertWebhookUrl = process.env.ROUTING_HEALTH_ALERT_WEBHOOK_URL || '', metricsToken = process.env.ROUTING_METRICS_TOKEN || '' } = {}) {
  if (!registry || !Array.isArray(registry.regions)) throw new Error('A routing region registry is required.');
  const allow = new Set(allowedOrigins);
  const limit = createRateLimiter({ max: rateLimit });
  const metrics = { http: new Map(), routes: new Map(), durationSum: 0, durationCount: 0 };
  const circuits = new Map();
  const circuitOpen = backendId => {
    const state = circuits.get(backendId);
    return Boolean(state && state.openUntil > Date.now());
  };
  const recordBackendFailure = backendId => {
    if (!backendId) return;
    const previous = circuits.get(backendId) || { failures: 0, openUntil: 0 };
    const failures = previous.failures + 1;
    circuits.set(backendId, {
      failures,
      openUntil: failures >= Math.max(1, circuitFailureThreshold) ? Date.now() + Math.max(1000, circuitCooldownMs) : 0
    });
  };
  const recordBackendSuccess = backendId => {
    if (backendId) circuits.delete(backendId);
  };
  const backendHealth = new Map();
  let healthRefreshInFlight = null;
    const healthAlertTimeoutMs = 3000;
  const notifyHealthTransition = async (backend, previous, current) => {
    if (!healthAlertWebhookUrl || previous === current || !['failed', 'passed'].includes(current)) return;
    let target;
    try { target = new URL(healthAlertWebhookUrl); } catch { return; }
    if (target.protocol !== 'https:') return;
    const payload = {
      event: current === 'failed' ? 'routing_backend_unavailable' : 'routing_backend_recovered',
      backendId: backend.id,
      kind: backend.kind,
      previousStatus: previous || 'unknown',
      status: current,
      checkedAt: new Date().toISOString()
    };
    const controller = new AbortController();
    const timer = setTimeout(() => controller.abort(), healthAlertTimeoutMs);
    try {
      const response = await healthAlertFetchImpl(target, {
        method: 'POST',
        headers: { 'Content-Type': 'application/json' },
        body: JSON.stringify(payload),
        signal: controller.signal
      });
      if (!response.ok) process.stderr.write('Routing health alert webhook returned HTTP ' + response.status + '\\n');
    } catch (error) {
      process.stderr.write('Routing health alert delivery failed: ' + (controller.signal.aborted ? 'timeout' : error.message) + '\\n');
    } finally { clearTimeout(timer); }
  };
  const enabledBackends = () => [
    ...registry.regions.filter(region => region.enabled !== false).map(backend => ({ ...backend, kind: 'regional' })),
    ...(registry.crossRegion && registry.crossRegion.enabled !== false ? [{ ...registry.crossRegion, kind: 'cross-region' }] : [])
  ];
  const refreshBackendHealth = () => {
    if (healthRefreshInFlight) return healthRefreshInFlight;
    healthRefreshInFlight = (async () => {
      const backends = enabledBackends();
      const results = await Promise.all(backends.map(async backend => {
        const previous = backendHealth.get(backend.id);
        const result = { ...(await probeRoutingBackend(backend, fetchImpl, healthProbeTimeoutMs)), kind: backend.kind };
        if (result.status === 'skipped' && previous?.status === 'passed') return { ...previous, kind: backend.kind };
        result.checkedAt = result.checkedAt || new Date().toISOString();
        if (previous?.status !== result.status) {
          notifyHealthTransition(backend, previous?.status || 'unknown', result.status).catch(() => {});
        }
        return result;
      }));
      backendHealth.clear();
      for (const result of results) backendHealth.set(result.id, result);
      return results;
    })().finally(() => { healthRefreshInFlight = null; });
    return healthRefreshInFlight;
  };
  const healthTimer = setInterval(() => { refreshBackendHealth().catch(error => process.stderr.write('Backend health refresh failed: ' + error.message + '\\n')); }, Math.max(1000, healthCheckIntervalMs));
  healthTimer.unref?.();

  const server = http.createServer(async (req, res) => {
    const requestId = randomUUID();
    const startedAt = Date.now();
    const requestUrl = new URL(req.url, 'http://gateway.local');
    const routeKind = requestUrl.pathname.startsWith('/route/v1/') ? 'route' : requestUrl.pathname === '/health' ? 'health' : requestUrl.pathname === '/ready' ? 'ready' : requestUrl.pathname === '/v1/regions' ? 'regions' : requestUrl.pathname === '/v1/coverage' ? 'coverage' : requestUrl.pathname === '/v1/backends/health' ? 'backend_health' : requestUrl.pathname === '/internal/metrics' ? 'metrics' : 'other';
    let selectedBackend = 'none', routeResult = '';
    res.setHeader('X-Request-Id', requestId);
    res.on('finish', () => {
      const durationMs = Date.now() - startedAt;
      const httpKey = [req.method, routeKind, res.statusCode].join('|');
      metrics.http.set(httpKey, (metrics.http.get(httpKey) || 0) + 1);
      if (routeKind === 'route') { const result = routeResult || (res.statusCode < 400 ? 'success' : 'error'); const key = [selectedBackend, result].join('|'); metrics.routes.set(key, (metrics.routes.get(key) || 0) + 1); metrics.durationSum += durationMs; metrics.durationCount += 1; }
      // Do not log request URLs or coordinates; they can reveal user movements.
      process.stdout.write(JSON.stringify({ event: 'http_request', requestId, method: req.method, route: routeKind, status: res.statusCode, durationMs, backend: selectedBackend, ...(routeKind === 'route' ? { result: routeResult || (res.statusCode < 400 ? 'success' : 'error') } : {}) }) + '\n');
    });

    const origin = req.headers.origin;
    if (origin && (allow.has('*') || allow.has(origin))) {
      res.setHeader('Access-Control-Allow-Origin', allow.has('*') ? '*' : origin);
      res.setHeader('Vary', 'Origin');
    } else if (origin) {
      json(res, 403, { code: 'OriginNotAllowed', message: 'This origin is not allowed.' });
      return;
    }
    res.setHeader('Access-Control-Allow-Methods', 'GET, OPTIONS');
    res.setHeader('Access-Control-Allow-Headers', 'Accept, Content-Type');
    res.setHeader('Access-Control-Max-Age', '600');
    if (req.method === 'OPTIONS') { res.writeHead(204); res.end(); return; }
    if (req.method !== 'GET') { json(res, 405, { code: 'MethodNotAllowed', message: 'Only GET is supported.' }); return; }

    const url = requestUrl;
    if (url.pathname === '/internal/metrics') {
      if (!metricsToken) { json(res, 404, { code: 'NotFound', message: 'Not found.' }); return; }
      const authorization = String(req.headers.authorization || '');
      const supplied = Buffer.from(authorization.replace(/^Bearer\s+/i, ''));
      const expected = Buffer.from(metricsToken);
      if (!/^Bearer\s+/i.test(authorization) || supplied.length !== expected.length || !timingSafeEqual(supplied, expected)) { json(res, 401, { code: 'Unauthorized', message: 'Metrics authentication required.' }); return; }
      res.writeHead(200, { 'Content-Type': 'text/plain; version=0.0.4; charset=utf-8', 'Cache-Control': 'no-store' });
      res.end(metricsResponse(metrics)); return;
    }
    if (url.pathname === '/health') { json(res, 200, { status: 'ok' }); return; }
    if (url.pathname === '/ready') {
      const backends = enabledBackends();
      const results = backends.map(backend => backendHealth.get(backend.id) || { id: backend.id, kind: backend.kind, status: 'unknown', reason: 'initial health check pending' });
      const ready = results.length > 0 && results.every(result => result.status === 'passed');
      json(res, ready ? 200 : 503, { status: ready ? 'ready' : 'not_ready', backends: results });
      return;
    }
    if (url.pathname === '/v1/backends/health') {
      if (!limit(req.socket.remoteAddress || 'unknown')) {
        json(res, 429, { code: 'RateLimited', message: 'Too many routing requests. Try again shortly.' });
        return;
      }
      const backends = enabledBackends().map(backend => {
        const result = backendHealth.get(backend.id);
        return {
          id: backend.id,
          kind: backend.kind,
          status: result?.status || 'unknown',
          checkedAt: result?.checkedAt || null,
          reason: result?.reason || 'initial health check pending'
        };
      });
      const counts = { passed: 0, failed: 0, unknown: 0, skipped: 0 };
      for (const backend of backends) counts[backend.status] = (counts[backend.status] || 0) + 1;
      json(res, 200, { status: counts.passed === backends.length && backends.length > 0 ? 'healthy' : counts.passed > 0 ? 'degraded' : 'not_ready', counts, backends });
      return;
    }
    if (url.pathname === '/v1/regions') {
      json(res, 200, { regions: registry.regions.filter(region => region.enabled !== false).map(({ id, bounds }) => ({ id, bounds })), crossRegionAvailable: Boolean(registry.crossRegion && registry.crossRegion.enabled !== false) });
      return;
    }
    if (url.pathname === '/v1/coverage') {
      if (!limit(req.socket.remoteAddress || 'unknown')) {
        json(res, 429, { code: 'RateLimited', message: 'Too many routing requests. Try again shortly.' });
        return;
      }
      const raw = url.searchParams.get('coordinates') || '';
      const pairs = raw.split(';');
      const coordinates = pairs.length >= 2 && pairs.length <= 100 ? pairs.map(pair => {
        const parts = pair.split(',');
        if (parts.length !== 2 || parts.some(part => part.trim() === '')) return null;
        const point = parts.map(Number);
        return point.every(Number.isFinite) && point[0] >= -180 && point[0] <= 180 && point[1] >= -90 && point[1] <= 90 ? point : null;
      }) : [];
      if (coordinates.length < 2 || coordinates.some(point => !point)) {
        json(res, 400, { code: 'InvalidCoverageRequest', message: 'Provide 2-100 coordinates as lon,lat;lon,lat.' });
        return;
      }
      json(res, 200, analyzeRouteCoverage(coordinates, registry));
      return;
    }
    if (!limit(req.socket.remoteAddress || 'unknown')) {
      json(res, 429, { code: 'RateLimited', message: 'Too many routing requests. Try again shortly.' });
      return;
    }

    const coordinates = parseRoutePath(url.pathname);
    if (!coordinates) { json(res, 400, { code: 'InvalidRouteRequest', message: 'Expected /route/v1/driving/lon,lat;lon,lat with valid global coordinates.' }); return; }
    let backend = selectRoutingBackend(coordinates, registry);
    if (!backend) {
      routeResult = 'no_coverage';
      json(res, 422, { code: 'NoRoutingCoverage', message: 'No single connected routing graph covers every requested coordinate.' });
      return;
    }

    // Avoid repeatedly waiting for a backend that recently failed at the transport layer.
    let circuitRerouted = false;
    if (circuitOpen(backend.id)) {
      const coverage = backend.selection === 'regional' ? analyzeRouteCoverage(coordinates, registry) : null;
      const fallback = coverage?.crossRegionCandidate ? registry.crossRegion : null;
      if (!fallback || fallback.enabled === false || circuitOpen(fallback.id)) {
        routeResult = 'circuit_open';
        json(res, 503, { code: 'RoutingBackendTemporarilyUnavailable', message: 'The routing backend is temporarily unavailable. Retry shortly.' });
        return;
      }
      backend = { ...fallback, id: fallback.id || 'cross-region', selection: 'cross-region' };
      circuitRerouted = true;
    }

    let activeBackend = backend;
    selectedBackend = activeBackend.id || 'regional';
    const requestBackend = async target => {
      const upstreamUrl = new URL(target.baseUrl.replace(/\/$/, '') + url.pathname);
      for (const [key, value] of url.searchParams) if (ALLOWED_QUERY.has(key)) upstreamUrl.searchParams.append(key, value);
      const controller = new AbortController();
      const timeout = setTimeout(() => controller.abort(), requestTimeoutMs);
      try {
        return await fetchImpl(upstreamUrl, { headers: { Accept: 'application/json' }, signal: controller.signal });
      } catch (error) {
        error.routingTimeout = controller.signal.aborted;
        throw error;
      } finally {
        clearTimeout(timeout);
      }
    };
    let activeFailureRecorded = false;
    try {
      let upstream;
      let failedOver = circuitRerouted;
      try {
        upstream = await requestBackend(activeBackend);
      } catch (primaryError) {
        // Fail over only for transport failures/timeouts, never for OSRM NoRoute or other HTTP responses.
        recordBackendFailure(activeBackend.id);
        activeFailureRecorded = true;
        const coverage = backend.selection === 'regional' ? analyzeRouteCoverage(coordinates, registry) : null;
        const fallback = coverage?.crossRegionCandidate ? registry.crossRegion : null;
        if (!fallback || fallback.enabled === false || fallback.id === backend.id || circuitOpen(fallback.id)) throw primaryError;
        activeBackend = { ...fallback, id: fallback.id || 'cross-region', selection: 'cross-region' };
        activeFailureRecorded = false;
        selectedBackend = activeBackend.id;
        failedOver = true;
        upstream = await requestBackend(activeBackend);
      }
      recordBackendSuccess(activeBackend.id);
      routeResult = upstream.ok ? (failedOver ? 'failover_success' : 'success') : 'upstream_error';
      const body = await upstream.text();
      if (body.length > 5_000_000) { json(res, 502, { code: 'UpstreamResponseTooLarge', message: 'The routing provider returned an oversized response.' }); return; }
      res.writeHead(upstream.status, {
        'Content-Type': upstream.headers.get('content-type') || 'application/json',
        'Cache-Control': 'no-store',
        'X-Routing-Backend': activeBackend.id || 'regional',
        'X-Routing-Selection': activeBackend.selection
      });
      res.end(body);
    } catch (error) {
      if (!activeFailureRecorded) recordBackendFailure(activeBackend.id);
      routeResult = error.routingTimeout ? 'timeout' : 'backend_unavailable';
      json(res, 502, { code: 'RoutingBackendUnavailable', message: error.routingTimeout ? 'The routing backend timed out.' : 'The routing backend could not be reached.' });
    }
  });
  server.on('close', () => clearInterval(healthTimer));
  refreshBackendHealth().catch(error => process.stderr.write('Initial backend health check failed: ' + error.message + '\\n'));
  return server;
}

async function main() {
  const registryPath = resolve(process.env.ROUTING_REGISTRY_PATH || new URL('./regions.json', import.meta.url).pathname);
  const loadRegistry = async () => {
    const parsed = JSON.parse(await readFile(registryPath, 'utf8'));
    const validation = validateRegistry(parsed);
    if (validation.errors.length) throw new Error('Invalid routing registry: ' + validation.errors.join(' '));
    return parsed;
  };
  const registry = await loadRegistry();
  const allowedOrigins = String(process.env.ROUTING_ALLOWED_ORIGINS || '').split(',').map(value => value.trim()).filter(Boolean);
  const port = Number(process.env.PORT || 8080);
  const host = process.env.HOST || '127.0.0.1';
  const server = createGatewayServer({ registry, allowedOrigins, rateLimit: Number(process.env.ROUTING_RATE_LIMIT || 60), healthCheckIntervalMs: Number(process.env.ROUTING_HEALTH_CHECK_INTERVAL_MS || 30_000), healthProbeTimeoutMs: Number(process.env.ROUTING_HEALTH_PROBE_TIMEOUT_MS || 4_000), metricsToken: process.env.ROUTING_METRICS_TOKEN || '' });
  server.listen(port, host, () => process.stdout.write('Routing gateway listening on ' + host + ':' + port + '\\n'));

  // Watch the containing directory so atomic rename-based registry deployments are observed.
  let reloadTimer;
  const watcher = watch(dirname(registryPath), (_event, filename) => {
    if (filename && filename.toString() !== basename(registryPath)) return;
    clearTimeout(reloadTimer);
    reloadTimer = setTimeout(async () => {
      try {
        const next = await loadRegistry();
        for (const key of Object.keys(registry)) delete registry[key];
        Object.assign(registry, next);
        process.stdout.write('Routing registry reloaded successfully.\\n');
      } catch (error) {
        process.stderr.write('Routing registry reload rejected; previous configuration remains active: ' + error.message + '\\n');
      }
    }, 150);
    reloadTimer.unref?.();
  });
  watcher.on('error', error => process.stderr.write('Registry watcher error: ' + error.message + '\\n'));
}
if (process.argv[1] && import.meta.url === pathToFileURL(process.argv[1]).href) {
  main().catch(error => { process.stderr.write(error.message + '\n'); process.exitCode = 1; });
}
