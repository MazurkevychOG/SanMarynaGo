## Registry validation

Run `node validate-registry.mjs regions.json` for structural checks; missing production metadata is reported as warnings. Use `node validate-registry.mjs regions.json --strict` before enabling a backend. Strict mode requires OSM source/path, source timestamp, graph version/build time, `coverageStatus: "validated"`, and a successful smoke-test record inside the configured bounds. Placeholder `.example` hosts are rejected for enabled backends. `registry.schema.json` publishes the JSON Schema contract; the Node validator additionally checks duplicate IDs and production readiness.

An empty registry is valid in CI while infrastructure is not yet provisioned, but it warns that routing is unavailable. Bounding boxes are only coarse selection indexes, not proof of road coverage. Smoke-test metadata must be produced by deployment automation after real route tests.

# SanMarynaGO Routing Gateway

A small Node.js 20+ HTTP gateway that keeps regional routing topology out of the navigation client. It accepts the existing OSRM-compatible route URL, selects one connected graph that covers every coordinate, and proxies the request to that backend.

## Local run

```bash
cp regions.example.json regions.json
ROUTING_REGISTRY_PATH=./regions.json HOST=127.0.0.1 PORT=8080 node server.mjs
```

The example registry is intentionally empty. Add real HTTPS backend URLs and verified coverage bounds before enabling routes. Configure the navigation client with `window.SANMARYNA_ROUTING_BASE_URL='https://your-gateway.example'` before `navigation.html` loads.

## Container deployment

The gateway can be built and run with Docker Compose on a Linux host with Docker Engine and the Compose plugin:

```bash
cd routing/gateway
cp regions.example.json regions.json
# Edit regions.json with real, tested HTTPS OSRM backend URLs and coverage bounds.
ROUTING_ALLOWED_ORIGINS='https://your-navigation-site.example' docker compose up -d --build
```

Compose binds to loopback by default. Put an HTTPS reverse proxy in front of it; do not change the bind address to a public interface without a secured proxy/firewall. The registry is mounted read-only from `regions.json`. The container runs as the unprivileged Node user and has a process health check. The example registry is empty, so routing requests return `NoRoutingCoverage` until real backends are configured.

## Registry format

```json
{
  "regions": [
    {
      "id": "region-id",
      "baseUrl": "https://regional-osrm.example",
      "bounds": [-10, 35, 5, 48],
      "enabled": true
    }
  ],
  "crossRegion": {
    "id": "connected-parent-graph",
    "baseUrl": "https://larger-osrm.example",
    "bounds": [-15, 30, 15, 55],
    "enabled": true
  }
}
```

Bounds are `[west, south, east, north]` in longitude/latitude degrees. A regional backend is eligible only if it contains **all** coordinates in the route request. When multiple regional graphs match, the smallest bounding area wins. If no regional graph contains the complete trip, the optional cross-region backend is considered. The gateway never concatenates independently calculated regional routes.

A bounding box is only a coarse routing-selection index, not proof that every road inside it is routable. The selected OSRM graph must actually contain the road network and connected path. Keep bounds conservative and validate coverage with smoke tests. For irregular territories, use non-overlapping deployment bounds or extend the registry to polygons/coverage indexes before operating at scale.

## Endpoints

- `GET /health` — process health.
- `GET /v1/regions` — enabled region IDs/bounds and whether cross-region routing is configured.
- `GET /route/v1/driving/{lon,lat;lon,lat}` — OSRM-compatible driving route proxy. Existing navigation client can use the gateway without provider-specific UI changes.

The gateway forwards only an allowlist of OSRM query parameters. It does not expose arbitrary upstream URLs or arbitrary OSRM services.

## Configuration

- `ROUTING_REGISTRY_PATH` — registry JSON path (defaults to `regions.json` next to the server).
- `HOST` / `PORT` — bind address and port (defaults to `127.0.0.1:8080`).
- `ROUTING_ALLOWED_ORIGINS` — comma-separated exact web origins. Empty means no browser cross-origin access; use explicit production origins. `*` is available only for non-credentialed public access.
- `ROUTING_RATE_LIMIT` — per-process, per-IP request limit per minute (default 60).

Node 20+ provides the built-in HTTP server and fetch API; no third-party runtime packages are required.

## Security and operations

- Put the gateway behind HTTPS/TLS and a reverse proxy. Do not expose regional OSRM ports directly to the internet.
- Configure exact CORS origins, firewall rules, rate limits and infrastructure-level abuse protection.
- The included in-memory rate limiter is a basic single-process safeguard, not distributed rate limiting. Use a shared gateway/proxy limiter for multiple replicas.
- Health is process-level only. Add upstream health checks, metrics, structured logs, alerts, registry validation and deployment rollback before production.
- The gateway returns 422 when no one connected graph covers the whole trip. This is intentional; it must not silently stitch independent route results.
- Registry bounds, backend URLs, source timestamps and graph versions must be maintained by deployment automation. Never add credentials or private tokens to the committed example registry.

## Current status

This is a deployable gateway skeleton, not a running service. The example registry has no active backends; no server, DNS name, TLS certificate, regional OSRM graph or hosting has been provisioned by this change.
