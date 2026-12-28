# SanMarynaGO Routing Gateway

A Node.js 20+ HTTP gateway that selects one connected regional OSRM graph for each route. The client remains independent of country-specific backends.

## First-time configuration

~~~bash
cd routing/gateway
mkdir -p config
cp regions.example.json config/regions.json
node validate-registry.mjs config/regions.json --strict
ROUTING_ALLOWED_ORIGINS='https://your-navigation-site.example' docker compose up -d --build
~~~

The starter registry is intentionally empty. Real backend URLs, coordinates and deployment metadata belong in the private config/regions.json, which is git-ignored. Do not commit internal infrastructure addresses or credentials. Put the gateway behind TLS/reverse proxy; Compose binds it to loopback by default.

## Registry and validation

Each backend has a stable ID, HTTPS baseUrl, bounds as [west,south,east,north], and (for production) data/graph metadata:

- dataSource, dataRegionPath, osmDataTimestamp
- graphVersion, graphBuiltAt
- coverageStatus: validated
- smokeTest: { status: passed, checkedAt, coordinate: [lon,lat] }
- healthCheckCoordinate: [lon,lat] for a live OSRM nearest-point probe

Run node validate-registry.mjs config/regions.json for development checks or add --strict before enabling production backends. The JSON Schema is in registry.schema.json. Strict validation requires the production metadata and health coordinate. The empty starter registry passes CI but is not route-ready.

A smoke-test record is an assertion from the build/deployment pipeline, not something the gateway can infer from a bounding box. Health probes confirm a configured coordinate snaps to the live OSRM graph; run a separate two-point route test before rollout.

## Blue/green graph rollout without gateway downtime

1. Build a new immutable graph using routing/osrm/build-region.sh.
2. Start a separate OSRM candidate service on its own local port.
3. Add it to config/regions.json with its health coordinate; run strict validation and route smoke test.
4. Write the next registry to config/regions.next.json, validate it, then atomically rename it to config/regions.json. The gateway watches the config directory and applies valid changes in memory without restarting. Invalid JSON or invalid metadata is rejected and the old registry stays active.
5. Keep the previous backend alive until the candidate is stable. Restore the previous registry atomically to roll back.

For a tested one-step switch, prepare a complete candidate backend JSON object with the same region ID and run:

~~~bash
node promote-region.mjs config/regions.json candidate-region.json 'originLon,originLat;destinationLon,destinationLat'
~~~

The command validates the full registry, checks the candidate nearest-point endpoint, verifies a real route with turn-by-turn steps, saves a timestamped backup, then atomically replaces the registry. Rollback also rejects symbolic-link snapshots and requires strict production metadata validation before using a previous region entry. The gateway applies the replacement without restarting. If any check fails, the active registry is left unchanged. The candidate must be a real HTTPS backend and both smoke-test coordinates must be inside its bounds.

The same promotion engine supports the optional `crossRegion` backend. Prepare a complete candidate JSON object with a globally unique backend ID and run this from the gateway directory:

~~~bash
node --input-type=module -e "import { readFile } from 'node:fs/promises'; import { promoteCrossRegion } from './promote-region.mjs'; const candidate = JSON.parse(await readFile('candidate-cross-region.json','utf8')); const result = await promoteCrossRegion({ registryPath: 'config/regions.json', candidate, routeCoordinates: 'originLon,originLat;destinationLon,destinationLat' }); console.log(result);"
~~~

This runs the same strict full-registry validation, candidate nearest-point probe, in-bounds route test, timestamped backup and atomic registry switch. It changes only `crossRegion`; regional entries remain unchanged. For the first registration, when `crossRegion` is currently `null`, pass `mode: 'add'` in the options object; for subsequent graph updates use the default `replace` mode. To restore the cross-region backend from a prior validated snapshot, use:

~~~bash
node rollback-region.mjs config/regions.json config/regions.json.backup-TIMESTAMP CROSS_REGION_ID 'originLon,originLat;destinationLon,destinationLat' --cross-region
~~~

The rollback validates the entire snapshot and live-tests the selected cross-region backend before changing the active registry. It does not bypass the promotion lock or recovery lock.

Use a distinct ID while old and new backend instances coexist. Keep old graph files and the previous registry until rollback is no longer needed.

## Recovering after an interrupted registry update

Promotions write a unique backup before atomically switching the registry. If the host restarts during a promotion, the active registry is not automatically replaced from a backup: inspect the state first. Backups are intentionally never deleted by the recovery utility.

From the gateway directory, run a dry-run:

~~~bash
node recover-registry.mjs config/regions.json
~~~

The utility validates the active registry, checks the promotion lock against the host boot ID and process state, and lists only verified stale lock/temp files. It refuses to proceed if a promotion is live or lock metadata is malformed. If the report is correct, apply the cleanup:

~~~bash
node recover-registry.mjs config/regions.json --apply
~~~

Only a stale `.lock` and abandoned `.next-PID` temporary files are eligible for removal. Timestamped `.backup-*` files and the active registry are preserved. The utility takes an exclusive recovery lock; new promotions refuse to start while recovery is running. A stale `.recovery.lock` is deliberately not removed automatically and requires operator inspection.

After cleanup, validate the registry and inspect available backups before deciding whether a rollback is needed:

~~~bash
node validate-registry.mjs config/regions.json --strict
ls -l config/regions.json.backup-*
~~~

Do not restore a backup blindly: use the normal health-checked rollback/promotion flow with a real route smoke test.

## Inspecting backups when the active registry is corrupt

If `regions.json` cannot be parsed or fails strict validation, do not copy a backup over it automatically. First inspect all timestamped backups:

~~~bash
node inspect-registry-backups.mjs config/regions.json
~~~

The report checks each regular `.backup-*` file using strict production validation, shows which contain enabled regions, and identifies backups that are eligible for manual review. It never edits the active registry or backup files. A strictly valid backup is only a structurally valid candidate: its backend may be offline or its graph may have changed. Before any explicit restore/promotion, verify the candidate's live health and a real two-point route with turn-by-turn steps. If no backup passes strict validation with an enabled region, do not switch routing. Exit code 2 means the active registry is invalid; exit code 1 means the inspection itself could not complete.

## Explicitly restoring a validated registry backup

A backup can be restored only after strict metadata validation and live verification of every enabled regional backend. Prepare a JSON file with a two-point driving smoke test for each enabled backend (coordinates are `[longitude, latitude]` and must lie inside that backend's bounds), for example:

~~~json
{
  "albania": [[19.49, 40.43], [19.50, 40.44]],
  "another-region": [[12.49, 41.89], [12.50, 41.90]]
}
~~~

Run the restore utility in dry-run mode first:

~~~bash
node restore-registry-backup.mjs config/regions.json config/regions.json.backup-TIMESTAMP route-tests.json
~~~

It checks the backup's strict schema, probes each enabled backend's configured nearest-point health coordinate, and requires a real route with turn-by-turn steps for every enabled regional or cross-region backend. Only after reviewing a successful report, run the same command with `--apply`.

Apply mode takes the exclusive recovery lock, refuses to proceed if a promotion lock exists, preserves the current active file byte-for-byte as a `.pre-restore-*` file, and atomically replaces the registry. It does not delete backups or graph files. The gateway watches the registry and reloads a valid replacement. This operation restores registry configuration only; it does not start containers, rebuild graphs, or repair an unavailable backend. Never skip the live checks or use sample coordinates as production evidence.

## Endpoints

- GET /health — gateway process health only.
- GET /ready — cached readiness snapshot; HTTP 200 only when every enabled OSRM backend passed its latest scheduled `/nearest` probe, otherwise HTTP 503. It does not wait for live probes on each request.
- GET /v1/backends/health — rate-limited, privacy-safe status for each enabled backend (`regional` / `cross-region`, `passed` / `failed` / `unknown` / `skipped`, last check time and a sanitized reason). It never returns backend URLs or health-check coordinates.
- GET /v1/regions — enabled region IDs/bounds and cross-region availability.
- GET /v1/coverage?coordinates=lon,lat;lon,lat — rate-limited diagnostic that explains the selected graph, matching regional candidates and why a regional or cross-region graph is required.
- GET /route/v1/driving/{lon,lat;lon,lat} — OSRM-compatible driving route proxy.
- GET /internal/metrics — Prometheus text metrics; available only when ROUTING_METRICS_TOKEN is configured and a matching Bearer token is supplied.

The gateway never stitches separate route results. A route must be covered by one connected graph.

### Route coverage decision

The gateway evaluates every coordinate in the requested trip, not just the origin. If one or more enabled regional graphs contain all coordinates, it selects the geographically smallest matching regional graph. Only when no single regional graph contains the complete trip does it consider the enabled `crossRegion` graph. If neither type covers every coordinate, the request returns `NoRoutingCoverage`; separate regional route results are never stitched together.

Use the diagnostic endpoint before routing to see the decision without exposing backend URLs:

~~~bash
curl --get 'https://YOUR-GATEWAY/v1/coverage' --data-urlencode 'coordinates=19.49,40.43;20.10,40.70'
~~~

A response reports `selection` (`regional`, `cross-region`, or null), `selectedBackend`, all matching regional candidate IDs, whether a cross-region candidate covers the trip, and a machine-readable `reason`. A regional match takes precedence even when the cross-region graph also covers the route. Coordinates must contain 2-100 valid longitude/latitude pairs. The endpoint performs a registry/bounds analysis only; it does not guarantee road connectivity or probe backend health. The actual OSRM route request remains the final connectivity test.

The gateway can retry a route on the configured `crossRegion` backend only when the selected regional backend fails at the transport layer (connection failure or timeout), and only when the cross-region graph's bounds contain every requested coordinate. It does not fail over on an HTTP response or an OSRM application result such as `NoRoute`, so a genuine routing result is never hidden by a second graph. A cross-region request is not retried through itself. Successful failover is identified by `X-Routing-Backend` and `X-Routing-Selection: cross-region`; logs record the backend actually used. A per-process circuit breaker counts consecutive transport failures for each backend (default threshold: 2). Once the threshold is reached, that backend is skipped for 30 seconds; a covering healthy cross-region backend is used directly where available. If no usable fallback exists, the gateway returns HTTP 503 quickly instead of waiting for another backend timeout. A successful request closes that backend's circuit and clears its failure count. HTTP errors and OSRM application responses do not count as transport failures. The circuit state is in memory and resets when the gateway restarts; it is not a substitute for persistent monitoring.


## Configuration

- ROUTING_REGISTRY_PATH — registry file path (default regions.json next to the server).
- ROUTING_ALLOWED_ORIGINS — comma-separated exact browser origins.
- ROUTING_RATE_LIMIT — per-process/IP requests per minute (default 60).
- `ROUTING_HEALTH_CHECK_INTERVAL_MS` — background backend health probe interval in milliseconds (default 30000).
- `ROUTING_HEALTH_PROBE_TIMEOUT_MS` — timeout for each backend health probe in milliseconds (default 4000).\n- `circuitFailureThreshold` / `circuitCooldownMs` — optional `createGatewayServer` settings; defaults are 2 consecutive transport failures and 30,000 ms cooldown.
- HOST / PORT — bind address/port.

The gateway refreshes enabled backend health in the background every 30 seconds by default (configurable through `ROUTING_HEALTH_CHECK_INTERVAL_MS`; individual probes time out after 4 seconds by default via `ROUTING_HEALTH_PROBE_TIMEOUT_MS`). When `ROUTING_HEALTH_ALERT_WEBHOOK_URL` is configured, it sends one notification when a backend changes into `failed` and one when it recovers to `passed`; repeated checks with the same status do not generate duplicate alerts. Webhook delivery is HTTPS-only, best-effort and limited to 3 seconds; notification failure does not interrupt routing. The initial probe starts at server startup. Health results are cached in memory and exposed through `/ready` and `/v1/backends/health`; closing the HTTP server stops the refresh timer. A skipped probe means that backend has no configured `healthCheckCoordinate` and must be configured before it can pass readiness. The health monitor is diagnostic: route requests still use transport-level failover and the circuit breaker as the final live check.

The gateway uses Node's built-in HTTP/fetch APIs and has no third-party runtime dependencies. The in-memory rate limiter is not distributed protection; keep infrastructure-level limits at the proxy/firewall.

## Operational observability

Every completed HTTP request emits one JSON log record to stdout (Docker captures it). Records include a generated request ID, method, route category, status, duration, selected backend and route outcome. Full URLs and route coordinates are deliberately excluded because they can reveal users' movements. The response includes the matching X-Request-Id header so support reports can be correlated without collecting location history.

The in-memory /internal/metrics endpoint exports low-cardinality Prometheus counters for HTTP status, route outcomes per backend, and aggregate route latency. It is disabled (404) unless a strong ROUTING_METRICS_TOKEN is configured. Set the token in the host's private Compose .env file (never commit it), recreate the gateway, then scrape the endpoint with an Authorization Bearer header. Do not publish this internal endpoint through Caddy or expose the token to browser clients. Metrics reset when the gateway container restarts; durable history belongs in the host's log/metrics collector.

Useful host commands:

~~~bash
docker compose logs --since=1h routing-gateway
docker compose logs --since=1h routing-gateway | grep '"route":"route"'
curl -H "Authorization: Bearer $ROUTING_METRICS_TOKEN" http://127.0.0.1:8080/internal/metrics
~~~

The systemd OSRM monitor separately records regional health transitions, recovery actions and optional administrator webhook notifications. Together these sources distinguish client routing errors, upstream failures, regional outages and recovery. No user coordinates are written to gateway request logs.

## Current status

This is deployment automation and gateway code, not an active service. No Linux host, DNS, TLS, OSRM graph, backend URL or hosting has been provisioned. The first deployment requires a Linux Docker host and region-specific capacity testing.
