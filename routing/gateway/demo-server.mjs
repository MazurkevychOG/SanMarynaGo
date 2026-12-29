import { createGatewayServer } from './server.mjs';

// Explicitly isolated, temporary integration-test gateway.
// This backend is a public demo service, not a production routing provider.
const registry = {
  regions: [{
    id: 'public-osrm-demo',
    baseUrl: 'https://router.project-osrm.org',
    bounds: [-180, -90, 180, 90],
    healthCheckCoordinate: [19.491, 40.455],
    enabled: true
  }],
  crossRegion: null
};

// The public OSRM demo asks clients to stay at or below one request per
// second. Serialize every upstream request globally within this process.
let nextRequestAt = 0;
let queue = Promise.resolve();
const delay = ms => new Promise(resolve => setTimeout(resolve, ms));
const throttledFetch = (...args) => {
  const request = queue.then(async () => {
    const waitMs = Math.max(0, nextRequestAt - Date.now());
    if (waitMs > 0) await delay(waitMs);
    nextRequestAt = Date.now() + 1000;
    return fetch(...args);
  });
  queue = request.then(() => undefined, () => undefined);
  return request;
};

const allowedOrigins = String(process.env.ROUTING_ALLOWED_ORIGINS || '')
  .split(',')
  .map(value => value.trim())
  .filter(Boolean);

const server = createGatewayServer({
  registry,
  allowedOrigins,
  rateLimit: Number(process.env.ROUTING_DEMO_RATE_LIMIT || 10),
  requestTimeoutMs: 20_000,
  healthCheckIntervalMs: 86_400_000,
  fetchImpl: throttledFetch
});

const port = Number(process.env.PORT || 8080);
server.listen(port, '0.0.0.0', () => {
  process.stdout.write('Temporary public-OSRM demo gateway listening on port ' + port + '\\n');
});
