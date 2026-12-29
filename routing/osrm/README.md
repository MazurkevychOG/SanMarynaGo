# SanMarynaGO — regional OSRM routing

This package builds immutable, versioned OSRM car-routing graphs from any Geofabrik region. The architecture is global: each region is a deployable data unit, not a country-specific code path.

## Requirements

Linux host, Docker Engine/Compose, curl, md5sum, sha256sum, jq (for route smoke tests), and enough CPU/RAM/disk for the selected OSM extract. The repository does not provision servers or hosting.

## Estimate server capacity before downloading a region

The build pipeline first checks the remote PBF file size using HTTPS response headers. It does not download the map for this estimate. It then compares the recommended resources with the target host and blocks the download if the host is below the estimate.

Run the estimate independently at any time:

~~~bash
cd routing/osrm
bash estimate-region-resources.sh https://download.geofabrik.de/europe/albania-latest.osm.pbf /opt/sanmarynago/routing/osrm/data
~~~

Default planning heuristic (not a hardware guarantee): disk = max(30 GiB, PBF size × 5 + 10 GiB); RAM = max(8 GiB total RAM, PBF size × 2 + 4 GiB). The extra disk headroom allows for temporary build files and a candidate graph; retained old versions require additional storage. Actual use depends on road-network complexity, OSRM profile, concurrency and graph versions kept.

Settings can be overridden for a deliberately smaller test host: `OSRM_MIN_DISK_GB`, `OSRM_MIN_RAM_GB`, `OSRM_DISK_MULTIPLIER`, `OSRM_RAM_MULTIPLIER`, `OSRM_DISK_OVERHEAD_GB`, and `OSRM_RAM_OVERHEAD_GB`. To bypass a failed recommendation explicitly, set `OSRM_ALLOW_RESOURCE_OVERRIDE=true`; this is at the operator's risk and is not recommended for production. If the source does not publish a usable Content-Length header, the estimator stops rather than downloading blindly.

## Adaptive host profile and resource limits

Before building, the pipeline detects the host's available logical CPUs and RAM (including a Docker/cgroup memory ceiling where present). It reserves memory for Ubuntu and shared services, leaves one CPU for the host when possible, then derives a conservative worker count from both CPU and memory capacity. The worker count is capped to avoid oversubscribing a small host.

The detected profile is applied automatically:
- `osrm-extract`, `osrm-partition` and `osrm-customize` receive OSRM's documented common `--threads` option.
- Each build container receives Docker CPU and memory limits.
- The temporary smoke-test router and deployed candidate router receive their own CPU/memory limits and `osrm-routed --threads` setting.
- The build manifest records the selected build thread count, CPU quota and memory limit.

The helper can be inspected independently:

~~~bash
bash detect-host-profile.sh
~~~

It prints shell export statements and a human-readable profile. The build/deploy scripts load it automatically; no manual tuning is required. For deterministic testing only, `OSRM_HOST_CPU_OVERRIDE` and `OSRM_HOST_MEMORY_BYTES_OVERRIDE` can override detected values. These are not recommended for production.

### Global graph-build queue and shared resource reservation

Every regional graph build first enters one host-wide lock queue stored at `$OSRM_DATA_DIR/.locks/global-build.lock`. Only one build can download, extract, partition, customize and smoke-test a graph at a time, even when the requested datasets are different. Other build jobs wait up to 24 hours by default; if the wait limit expires, the job exits without starting. Set `OSRM_BUILD_QUEUE_WAIT_SECONDS` to change the limit. The underlying Linux file-lock scheduler serializes waiters, but does not promise strict FIFO ordering when several jobs arrive at exactly the same time.

The builder also takes the same runtime-allocation lock used by candidate deployment and holds it for the full build lifecycle. It calculates the available build CPU/RAM/thread allowance after accounting for all managed regional router containers. The resulting Docker limits and OSRM thread count are applied to the build and temporary smoke-test router. A candidate deployment waits for the build to release this lock, so it cannot consume the resources reserved for the build. Existing navigation containers continue serving routes; the queue never stops or resizes them.

If existing managed containers have missing or invalid allocation labels, or no safe capacity remains, the build fails closed before downloading the PBF. The pre-download disk/RAM estimate remains an additional capacity gate. This queue applies to builds that use `build-region.sh`; do not launch OSRM graph-building Docker commands manually outside it.

Test the queue behavior (uncontended acquisition, waiting, and timeout) with:

~~~bash
bash test-build-queue.sh
~~~

### Global runtime admission control for multiple regions

Candidate deployment uses `allocate-runtime-resources.sh` to calculate the remaining OSRM runtime budget across all managed regional containers on the host. Each candidate receives only the remaining thread, CPU and memory allowance; Docker enforces the CPU/RAM limits and OSRM receives the allocated `--threads` value. The allocation is recorded in Docker labels so the next deployment can account for it. A host-wide lock covers the capacity check and container start, preventing two simultaneous candidate deployments from claiming the same capacity.

The allocator includes stopped managed containers because the recovery monitor may start them later. If an existing managed container has no valid allocation labels, the next deployment fails closed rather than guessing its resource use. Review its actual Docker limits and migrate/redeploy it in a controlled maintenance window; this allocator never resizes, stops or restarts existing regions. If no safe capacity remains, deployment is rejected before starting the new container. Add host capacity or schedule the new region for a separate host instead of bypassing the check.

Run the deterministic allocation test with:

~~~bash
bash test-runtime-allocation.sh
~~~

This is admission control for candidate OSRM runtime containers; it does not dynamically rebalance live regions. Graph builds are separately serialized by the global build queue described above. Existing services are deliberately left untouched.

The profile is intentionally conservative, not a promise that every extract will fit. The pre-download resource estimator remains the first gate; actual build logs and host monitoring should guide later tuning. OSRM documents `--threads` as a common option accepted by its command-line tools. See the [official OSRM command-line tools reference](https://project-osrm.org/docs/v26.4.0/tools).

## Build a new graph version without touching the live graph

~~~bash
cd routing/osrm
OSM_REGION_PATH=europe/albania \
OSRM_TEST_COORDINATES='19.4900,40.4600;19.5000,40.4700' \
./build-region.sh
~~~

Any Geofabrik extract path can be used, for example north-america/us/california. The script downloads the PBF and matching MD5 file, verifies the checksum, records a SHA-256 digest and source Last-Modified timestamp, then builds an MLD graph in a new immutable folder:

data/versions/{dataset}/{UTC-build-version}/

The output includes manifest.json with source, data timestamp, graph version, build time, image tag, checksum and test results. The builder also performs a read-only OSM road-topology audit directly against the downloaded PBF before graph extraction. It uses `python3-osmium` (installed by the Ubuntu host bootstrap) and a temporary SQLite database, then stores `osmConnectivity` in the graph manifest. The report summarizes routable road ways/nodes, shared OSM nodes, unshared endpoints, isolated-way candidates, and a complete road-way connected-component decomposition. Two routable ways belong to the same component when they share at least one OSM node; all nodes in each way are considered, including interior nodes. The disk-backed union-find implementation avoids building the full adjacency graph in RAM. It uses union-by-size and path compression to keep parent trees shallow, streams ways at each shared node instead of materializing a high-degree junction's full way list, and keeps component membership/aggregation in SQLite. The report includes the total component count, largest component size/share, singleton and small-component counts, and the 20 largest components with highway-class breakdowns. Those top components also receive advisory `high`/`medium`/`low` review priorities using component size, major/tertiary road classes and isolated-endpoint signals. `high` is deliberately narrow (at most two ways, a major road class and at least one way with both endpoints unshared); it still does not mean the data is defective. Review priorities are heuristic and apply to the reported top 20 only. Large-extract runtime and disk use depend on road density and SQLite I/O; the audit is disk-backed but is not constant-time or a substitute for host capacity planning. Every real PBF audit now records `performance` in the JSON report: input PBF bytes, temporary SQLite database bytes, PBF read/index seconds, topology analysis seconds, total seconds and process peak RSS. These measurements are captured on the host that runs the audit; peak RSS is process-wide and should be interpreted as an upper bound if the process has already done other work. Use representative small, medium and full-region extracts on the target host and compare the metrics before setting resource limits. No real large-PBF benchmark has been claimed yet because no Linux OSRM host/PBF workload is currently available in this development session. These are review signals, not automatic build failures: islands, private/service roads, tracks, ferries, bridges, tunnels, access restrictions and extract boundaries can create legitimate separate components. A component boundary does not prove a routing defect, and this topology audit does not prove network completeness or OSRM turn-restriction correctness. It does not modify the PBF or graph. OSRM_TEST_COORDINATES supplies a basic smoke route. A graph is marked `validated` only when OSRM_COVERAGE_TESTS_FILE also supplies at least three distinct representative origin/destination pairs and every route passes against the temporary graph. Each route must return distance, duration and turn-by-turn steps, and both endpoints must snap within OSRM_MAX_SNAP_DISTANCE_METERS (250 m by default). Without the suite, the graph is only `smoke-tested` and candidate deployment is blocked. This sampled suite is a practical regression gate, not mathematical proof that every road in a region is connected or mapped. Failed builds remain in a staging folder for diagnosis. Existing graph files are never overwritten or switched automatically.

### Representative route coverage suite

Create a private JSON file on the Linux routing host (do not commit private test coordinates if they reveal sensitive locations). It must contain at least three unique test IDs and coordinate pairs:

```json
{
  "requiredTypes": ["urban", "rural", "inter-settlement", "edge"],
  "routes": [
    {"id": "urban-link", "type": "urban", "origin": "10.0000,50.0000", "destination": "10.0100,50.0100"},
    {"id": "rural-link", "type": "rural", "origin": "11.0000,51.0000", "destination": "11.0200,51.0200"},
    {"id": "intercity-link", "type": "inter-settlement", "origin": "12.0000,52.0000", "destination": "12.0500,52.0500"},
    {"id": "edge-link", "type": "edge", "origin": "12.1000,52.1000", "destination": "12.1500,52.1500"}
  ]
}
```

Each route must be classified as `urban`, `rural`, `inter-settlement`, `edge` or `cross-region`. By default, every suite must cover urban, rural and inter-settlement corridors; the optional `requiredTypes` list can add `edge` and/or `cross-region` when the dataset and deployment architecture require them. It cannot remove the three baseline classes. Include multiple edge corridors where practical, and use `cross-region` tests for journeys that cross regional dataset boundaries. Replace all illustrative coordinates with known routable points in the selected dataset. Set `OSRM_COVERAGE_TESTS_FILE=/etc/sanmarynago/coverage-tests.json` for both the build and candidate deployment. The lifecycle command refuses to start without a valid suite; the builder runs every route against the temporary graph, and the candidate script repeats the checks against the parallel candidate. When Caddy public HTTPS verification is enabled, the same suite is run through the public URL as well. The manifest stores each test's ID, corridor type, coordinates, distance, duration, step count and snap distance, plus required and covered corridor classes. Baseline comparison also requires the same corridor classes and route classifications across graph versions.

Optional settings: OSM_DATASET_NAME, OSM_DATA_VERSION, OSRM_DATA_DIR, OSRM_IMAGE and KEEP_PBF=true. Repeated scheduled runs skip rebuilding when the PBF SHA-256 and OSRM image match a previously validated graph. The end-to-end lifecycle records the exact reused graph version and can deploy that existing graph as a parallel candidate; it does not assume the caller's newly requested version directory exists. Pin OSRM_IMAGE to a tested version/digest in production rather than relying on latest.

A weekly systemd timer template is provided in systemd/. It builds and validates a candidate graph on a Linux Docker host; it does not promote it automatically. See systemd/README.md for installation.


## Active graph data freshness

The active registry carries the source timestamp and graph version for every regional and optional cross-region backend. Check whether the graphs are still within the freshness window without downloading or rebuilding anything:

~~~bash
OSRM_DATA_DIR=/var/lib/sanmarynago/osrm \
ROUTING_REGISTRY_PATH=/opt/sanmarynago/routing/gateway/config/regions.json \
./check-region-freshness.sh --max-age-days 45
~~~

The checker locates each active graph's immutable manifest and reports `fresh`, `stale`, `unknown` or `missing-manifest`. Exit code 1 indicates stale source data; exit code 2 indicates missing or invalid metadata. Add `--json` for automation. It is strictly read-only: it does not change routes, restart containers, delete graphs or promote a candidate.

A daily systemd timer is installed by the Ubuntu bootstrap but left disabled until the dedicated `osrm` account can read the registry and graph manifests. See `systemd/README.md`. A stale graph is a signal to build a new immutable candidate using the existing weekly update service. Candidate route tests, public HTTPS checks and explicit Gateway promotion remain mandatory; age alone never switches live traffic.

## One-command candidate deployment

After a graph has been built and its manifest reports `coverageStatus: validated`, start it as a parallel candidate and generate a Gateway registry entry:

~~~bash
./deploy-region-candidate.sh REGION_ID DATASET VERSION PORT HTTPS_BASE_URL \
  WEST,SOUTH,EAST,NORTH HEALTH_LON,HEALTH_LAT ORIGIN_LON,ORIGIN_LAT DEST_LON,DEST_LAT
~~~

Example (illustrative coordinates and domain only):

~~~bash
./deploy-region-candidate.sh albania albania 20261228T120000Z 5101 \
  https://routing.example.com/osrm/albania \
  18.0,39.5,21.2,42.8 19.4900,40.4600 19.4900,40.4600 19.5000,40.4700
~~~

The script verifies the immutable graph and manifest, starts a uniquely named candidate container bound to loopback, waits for a nearest-point response, tests a real route with turn-by-turn steps, writes `routing/gateway/candidate-{id}.json`, and validates the entry in strict mode together with the existing private registry. A failed check removes the candidate container; a successful candidate remains running.

The public HTTPS URL must already be configured on a TLS reverse proxy to forward to the candidate's local port. The script does not create DNS, TLS or firewall rules. With the supplied Caddy template, create the regional path using `sudo bash routing/deployment/configure-caddy-osrm-region.sh REGION_ID LOCAL_PORT`; the resulting public base URL is `https://YOUR_DOMAIN/osrm/REGION_ID`. The Gateway health probe preserves this path prefix, so the same URL works for both route requests and readiness checks. It never edits the active Gateway registry or switches traffic. Review the candidate and complete the HTTPS external check and safe registry rollout manually. The old backend should remain available for rollback.

## Run a versioned graph

The Compose service accepts a path relative to data/ without the .osrm suffix:

~~~bash
OSRM_GRAPH_NAME='versions/albania/20261228T120000Z/albania-20261228T120000Z' \
OSRM_PORT=5001 docker compose -p region-candidate up -d
~~~

The service remains bound to loopback by default. Use a distinct Compose project name and port for a candidate graph; the Compose file supports parallel instances. Do not stop the active router until the candidate has passed its health and route tests.

## Health and route tests

A region health check is a real OSRM nearest request using a configured healthCheckCoordinate: [lon, lat]. A route smoke test must use two known routable coordinates:

~~~bash
OSRM_BASE_URL=http://127.0.0.1:5001 \
OSRM_TEST_COORDINATES='19.4900,40.4600;19.5000,40.4700' \
./test-route.sh
~~~

The gateway exposes GET /ready. It checks every enabled backend's configured nearest-point coordinate and returns HTTP 200 only when all enabled backends respond correctly. GET /health remains a process-only check.

## Safe rollout and rollback

1. Build the new graph in a fresh version directory. Never modify the graph currently used by a running OSRM process.
2. Start it as a separate candidate service on a different local port (blue/green deployment).
3. Add the candidate backend to the private gateway registry with enabled=true, a conservative bounds box and a health-check coordinate. Run strict registry validation and a two-point route smoke test.
4. Atomically replace routing/gateway/config/regions.json with the validated registry. The gateway watches the containing directory and applies valid replacements in memory; invalid files are rejected and the previous registry remains active. Existing requests already routed to the previous backend can finish.
5. Keep the previous backend running during the observation period. To roll back, atomically restore the previous registry. Stop the old service only after the new service is stable.

Do not reuse the same region ID for a new graph version if both old and new backends need to coexist during rollout. Use a versioned backend ID or a temporary candidate ID, then update the production region entry after verification. The registry is routing metadata; the gateway does not download OSM data or build graphs itself.

## Multi-region strategy

Use a regional graph for trips fully contained by that graph. For cross-region journeys, configure a connected parent graph that contains the entire trip. Never concatenate separately routed regional results. Bounding boxes are a coarse selection index, not proof of complete road coverage.

## Security, cost and licensing

Keep raw OSRM ports private behind the gateway/reverse proxy. Set exact CORS origins, rate limits, firewall rules and TLS. OSM road data is © OpenStreetMap contributors and available under ODbL; provide attribution and comply with its terms when distributing derived databases.

## Current limitations

- Car profile only; pedestrian/bicycle profiles require separate graphs and client work.
- OSRM uses OSM road data, not live traffic.
- No public production host, domain, TLS certificate, graph or monitoring is provisioned by these scripts.
- The first deployment still requires a Linux host with Docker and enough resources for the chosen extract.


## End-to-end regional lifecycle command

For a new region version, one command can run the build and candidate stages in order:

~~~bash
./run-region-lifecycle.sh REGION_ID DATASET OSM_REGION_PATH VERSION PORT HTTPS_BASE_URL \
  WEST,SOUTH,EAST,NORTH HEALTH_LON,HEALTH_LAT ORIGIN_LON,ORIGIN_LAT DEST_LON,DEST_LAT
~~~

Example (illustrative values only):

~~~bash
./run-region-lifecycle.sh albania albania europe/albania 20261228T183000Z 5101 \
  https://routing.example.com/osrm/albania \
  18.0,39.5,21.2,42.8 19.4900,40.4600 19.4900,40.4600 19.5000,40.4700
~~~

The command downloads and verifies the Geofabrik extract, builds an immutable MLD graph, performs a real local route smoke test, starts a parallel candidate container, and writes a candidate Gateway JSON entry after strict validation. It stops before production promotion by design. Configure and externally verify the TLS reverse proxy, then use the Gateway rollout procedure. A failed stage exits immediately; the active Gateway registry is never changed by this command. Use a unique VERSION for each build and pin OSRM_IMAGE to a tested tag or digest for production.


## Optional automated Caddy candidate registration

Append `--configure-caddy` to the final argument list of `deploy-region-candidate.sh` or `run-region-lifecycle.sh`. After the local OSRM checks pass, the script adds the region path to Caddy, reloads it, and verifies both the public HTTPS nearest endpoint and a real route. DNS must already point to this host and TCP ports 80/443 must be reachable. This option does not create DNS, TLS or firewall rules, refuses to overwrite an existing regional snippet, and does not promote the Gateway registry. If an external check fails, the new Caddy snippet is removed, Caddy is reloaded, and the candidate container is removed. The default mode remains unchanged and leaves Caddy configuration untouched.


## Regional graph version retention

Version folders are immutable. The retention manager protects the newest versions, every graph referenced by the active Gateway registry or a candidate JSON file, and every graph mounted by any Docker container (including stopped containers). Incomplete or malformed build directories are deliberately retained for diagnosis. Cleanup is serialized with graph builds and candidate deployment by a per-dataset lock.

Inspect disk usage and the cleanup plan (safe dry-run; no deletion):

~~~bash
cd routing/osrm
OSRM_DATA_DIR=/var/lib/sanmarynago/osrm bash manage-region-versions.sh DATASET --keep 3
~~~

Apply only after reviewing the list:

~~~bash
OSRM_DATA_DIR=/var/lib/sanmarynago/osrm bash manage-region-versions.sh DATASET --keep 3 --apply
~~~

The default keeps the three newest completed versions. The active/registered graph and all container-mounted graphs are protected even when older. Set `OSRM_KEEP_VERSIONS` to change the default. The command never deletes incomplete build directories and never stops containers. Ensure candidate JSON files are removed only after the corresponding candidate is no longer needed; their graph versions are intentionally protected.

## Rollback behavior

Promotion is deliberately transactional: the Gateway promotion command runs strict registry validation plus a live nearest and real route test before writing. It writes a timestamped backup of the previous registry, then atomically renames the new registry into place. If validation or route testing fails, the live registry is unchanged. To roll back a successful promotion, restore the exact backup file atomically on the host, then allow the Gateway registry watcher to reload it:

~~~bash
cd /opt/sanmarynago/routing/gateway/config
sudo cp regions.json.backup-YYYY-MM-DDTHH-MM-SS-sssZ regions.json.rollback
sudo mv regions.json.rollback regions.json
~~~

Keep the previous OSRM container and graph available throughout the observation period. The retention manager protects the old graph while it remains referenced by the active registry or mounted by a container; do not remove the previous service until the new backend is stable.


## Automatic regional backend monitoring and recovery

Candidate containers carry explicit Docker labels for their region ID, immutable graph version and local port. The monitor reads enabled backends from the private Gateway registry, finds the exact matching managed container, and probes its local OSRM nearest endpoint. If the container is stopped it starts it; if it is running but the nearest probe fails it restarts it once and retries. Ambiguous container matches are reported as failures and are never restarted automatically. The monitor does not alter the Gateway registry, promote candidates, or delete graph data.

Install the systemd monitor service and timer after deploying the repository to `/opt/sanmarynago`:

~~~bash
sudo cp routing/osrm/systemd/sanmarynago-osrm-monitor.service /etc/systemd/system/
sudo cp routing/osrm/systemd/sanmarynago-osrm-monitor.timer /etc/systemd/system/
sudo systemctl daemon-reload
sudo systemctl enable --now sanmarynago-osrm-monitor.timer
sudo systemctl start sanmarynago-osrm-monitor.service
sudo systemctl status sanmarynago-osrm-monitor.timer
sudo journalctl -u sanmarynago-osrm-monitor.service -n 100 --no-pager
~~~

The timer checks every minute. Recovery attempts for the same region are limited by a five-minute cooldown to prevent restart loops. The service runs as the `osrm` user in the Docker group and expects the private registry at `/opt/sanmarynago/routing/gateway/config/regions.json`. Each enabled region must have a healthCheckCoordinate and exactly one matching container label set.

### Admin outage and recovery notifications

The monitor supports an optional provider-neutral HTTP webhook. It sends a JSON POST when a backend changes to `unhealthy`, when it recovers, and (while it remains unavailable) at the configured repeat interval. The default repeat interval is one hour. Repeated checks in the same state do not create a notification every minute. If no webhook is configured, events are still written to the systemd journal. A webhook delivery failure is logged and does not hide the backend failure.

Create the protected environment file from the template:

~~~bash
sudo install -d -m 0750 /etc/sanmarynago
sudo install -o root -g osrm -m 0640 routing/osrm/systemd/osrm-monitor.env.example /etc/sanmarynago/osrm-monitor.env
sudo nano /etc/sanmarynago/osrm-monitor.env
~~~

Set `OSRM_ALERT_WEBHOOK_URL` to your alert receiver's HTTPS endpoint. If it requires bearer authentication, set `OSRM_ALERT_WEBHOOK_BEARER_TOKEN`. Do not commit real URLs containing secrets or tokens to Git. The receiver must accept a JSON POST with `source`, `region`, `status` (`unhealthy` or `recovered`), `detail`, `graphVersion` and `timestamp`. The monitor does not assume a specific provider's message format.

After editing the environment file, run:

~~~bash
sudo systemctl start sanmarynago-osrm-monitor.service
sudo journalctl -u sanmarynago-osrm-monitor.service -n 100 --no-pager
~~~

A backend must be deployed with the labelled candidate script. Existing containers deployed before labels were introduced need a controlled redeployment; the monitor reports unmatched containers and does not guess which one to restart.


## Disk capacity monitoring and growth forecast

The host bootstrap installs a daily storage-monitor systemd service/timer but leaves it disabled until the operator reviews the thresholds. The monitor checks the filesystem holding OSRM graph data, and optionally a separate locally mounted backup destination. It checks both free bytes and free inodes, deduplicates alerts by filesystem state, and sends recovery notifications when pressure clears. It uses the same optional private webhook settings as routing backup alerts.

The monitor also keeps up to 30 daily free-space samples and estimates a linear free-space decline from observed history. It warns when that trend could reach the configured minimum reserve within 14 days. This is an operational estimate, not a guarantee: graph builds, retention cleanup, logs and other workloads can cause sudden changes. At least two samples separated by 24 hours are required before a forecast is available.

Configure the private file and enable the timer after host deployment:

~~~bash
sudo install -o root -g root -m 0600 routing/deployment/routing-storage-monitor.env.example /etc/sanmarynago/routing-storage-monitor.env
sudo nano /etc/sanmarynago/routing-storage-monitor.env
sudo systemctl enable --now sanmarynago-storage-monitor.timer
sudo systemctl start sanmarynago-storage-monitor.service
sudo journalctl -u sanmarynago-storage-monitor.service -n 100 --no-pager
~~~

Defaults: warning below 20% free, critical below 10% free, or below 20 GiB free; inode pressure uses the percentage thresholds. Adjust STORAGE_WARNING_FREE_PERCENT, STORAGE_CRITICAL_FREE_PERCENT, STORAGE_MIN_FREE_GIB, STORAGE_FORECAST_DAYS, STORAGE_HISTORY_DAYS and STORAGE_ALERT_REPEAT_SECONDS. To monitor a separate locally mounted backup volume, set ROUTING_BACKUP_MOUNT. Remote S3/SFTP backup capacity is not visible to the host filesystem monitor and remains subject to the storage provider's quota/alerts.

Run the check manually with the same service environment using sudo systemctl start sanmarynago-storage-monitor.service. The timer runs daily at 05:30. No monitoring is active until a Linux host is provisioned and the timer is enabled.


## Automatic safe reclamation when disk space is low

A separate daily systemd timer can reclaim obsolete graph versions only when the OSRM data filesystem falls below the configured free-space reserve (20 GiB by default). It invokes the same per-dataset retention manager with `--min-free-gib` and `--apply`. The manager keeps the newest three completed versions, every graph referenced by the active Gateway registry or candidate files, and every graph mounted by any Docker container (including stopped containers). It never deletes incomplete or malformed build directories, never stops a router, and only removes version directories beneath the OSRM version root. Backup repositories and unrelated files are outside its deletion scope.

The cleanup is conservative: if protected graphs and the newest retained versions occupy too much space, it stops and reports that manual capacity expansion or a retention review is needed. It does not override the protections to force the target. The timer is installed but disabled by the host bootstrap; enable it only after reviewing the reserve and retention settings:

~~~bash
sudo systemctl enable --now sanmarynago-osrm-reclaim.timer
sudo systemctl start sanmarynago-osrm-reclaim.service
sudo journalctl -u sanmarynago-osrm-reclaim.service -n 100 --no-pager
~~~

Change `OSRM_RETENTION_MIN_FREE_GIB` and `OSRM_KEEP_VERSIONS` in the service unit's environment settings to suit the host. Before applying cleanup manually, inspect the dry-run plan:

~~~bash
OSRM_DATA_DIR=/var/lib/sanmarynago/osrm bash manage-region-versions.sh DATASET --keep 3 --min-free-gib 20
~~~

Only the systemd service passes `--apply`. The standalone manager remains dry-run by default.


## Cross-version route regression comparison

For an update to an already deployed region, provide the previous graph's manifest when running the build:

~~~bash
OSRM_BASELINE_COVERAGE_MANIFEST=/var/lib/sanmarynago/osrm/versions/DATASET/ACTIVE_VERSION/manifest.json \
OSRM_MAX_DISTANCE_CHANGE_PERCENT=30 \
OSRM_MAX_DURATION_CHANGE_PERCENT=60 \
./build-region.sh
~~~

The candidate is compared with the prior graph using the same route IDs and exact coordinate pairs. A missing route, changed coordinates, or absolute distance/duration deviation above the configured thresholds fails the build before its manifest can be marked validated. Defaults are 30% for distance and 60% for duration. The comparison report is embedded in the new graph manifest. If no baseline manifest is supplied (for a first-ever graph build), the build reports that comparison was skipped; representative route tests remain mandatory. This is a sampled regression gate, not proof that every road segment is present. No live registry or production route is switched.


## Automatic baseline discovery from the active Gateway registry

The end-to-end lifecycle now resolves the previous graph manifest automatically before building. It reads the active registry from `ROUTING_REGISTRY_PATH` (default: `routing/gateway/config/regions.json`), matches the exact OSM data-region path and enabled/validated status (so versioned blue/green candidate IDs still find the currently active graph), then locates the immutable manifest for the active graph version under `OSRM_DATA_DIR/versions`. The manifest must contain a passing representative coverage report. If found, the lifecycle exports it as `OSRM_BASELINE_COVERAGE_MANIFEST`, so the route regression comparison runs without manual path entry.

For a first deployment (no active backend with that ID), comparison is explicitly skipped and reported. An invalid registry, ambiguous match, missing active manifest or unvalidated baseline stops the lifecycle instead of silently skipping the comparison. An explicit `OSRM_BASELINE_COVERAGE_MANIFEST` still overrides automatic discovery. The resolver is read-only and does not edit the registry, graph files or running services.

~~~bash
ROUTING_REGISTRY_PATH=/opt/sanmarynago/routing/gateway/config/regions.json \
OSRM_DATA_DIR=/var/lib/sanmarynago/osrm \
OSRM_COVERAGE_TESTS_FILE=/etc/sanmarynago/coverage-tests.json \
./run-region-lifecycle.sh REGION_ID DATASET OSM_REGION_PATH VERSION PORT HTTPS_BASE_URL \
  WEST,SOUTH,EAST,NORTH HEALTH_LON,HEALTH_LAT ORIGIN_LON,ORIGIN_LAT DEST_LON,DEST_LAT
~~~


## Benchmark OSM topology-audit resource use

After a Linux host is available, run the audit sequentially against representative small, medium and full-region PBF extracts. This creates one complete audit JSON per input plus a compact comparison summary. Inputs are read-only; do not run concurrent benchmark jobs when comparing peak memory.

~~~bash
cd routing/osrm
bash benchmark-osm-audit.sh /opt/sanmarynago/routing/benchmarks \
  small=/data/extracts/small.osm.pbf \
  medium=/data/extracts/medium.osm.pbf \
  full=/data/extracts/region.osm.pbf
~~~

Each label must be unique and contain only letters, numbers, dots, underscores or hyphens. The output directory must not already contain a report with the same label. The summary records input and temporary SQLite sizes, road-way/component counts, elapsed stages and peak process RSS. Runs are deliberately sequential to avoid overlapping SQLite work and misleading resource comparisons. Use the same host and similar background load for meaningful comparisons. The script does not download extracts, change PBFs, tune limits or claim a benchmark result until it has actually run on the target host.


## OSM audit structural quality gate

Every OSRM region build now validates the generated topology-audit report before graph extraction begins. A missing/unsupported report schema, incomplete connected-component analysis, zero routable road ways, or inconsistent counters blocks the build. The gate writes `osm-audit-quality.json` alongside `osm-connectivity-report.json`.

Disconnected components and isolated major-road candidates are **review advisories**, not automatic blockers: islands, legitimate dead ends, access roads and extract boundaries can be disconnected in valid data. A `review` status therefore permits the build to continue but records the signals for operator review. This gate checks report integrity and highlights topology risks; it does not prove map completeness or replace the required route coverage and cross-version regression checks.


### OSM audit structural quality gate

Immediately after the read-only PBF topology audit, `build-region.sh` runs `validate-osm-audit-report.py`. The gate writes `osm-audit-quality.json` and embeds the result in the immutable graph manifest as `osmAuditQuality`.

The gate has three outcomes:
- `blocked`: invalid/missing schema, incomplete topology analysis, impossible counters, malformed required sections or invalid component entries. The build stops before OSRM graph extraction.
- `review`: report structure is valid, but topology review signals exist (for example a small disconnected component containing a major road class) or the report explicitly reminds that topology is not a completeness proof. The build may continue; these are not automatic defects.
- `passed`: structure is valid and no review advisories were emitted.

This deliberately separates data-integrity failures from geographic anomalies. A disconnected island, cul-de-sac, restricted road or extract-edge fragment is not automatically a build blocker. Candidate activation still requires the independent representative route-coverage suite, baseline regression checks where a baseline exists, candidate health checks and explicit registry promotion. The quality gate is not a substitute for those checks.

The validator rejects booleans where integer counters are required, validates list/object/boolean field types, and handles malformed JSON/report structures as a controlled failure rather than allowing an unhandled exception. Its unit tests cover incomplete analysis, zero roads, inconsistent counters, malformed sections and advisory-only major-road components.


## Immutable OSRM graph integrity inventory

After OSRM extraction, partitioning and customization finish, the build records every generated `GRAPH_VERSION.osrm*` component in the graph manifest. Each entry contains its exact basename, byte size and SHA-256 digest. The inventory is created **after** graph generation and final versioned renaming, not from the temporary build inputs.

Before a candidate container starts, `verify-built-graph.sh` checks:
- the manifest contains a valid integrity inventory with unique safe component names;
- the required MLD files (`.osrm`, `.partition`, `.cells`, `.cell_metrics` and `.properties`) exist and are non-empty;
- the directory contains exactly the component files recorded in the manifest;
- every component is a regular non-symlink file with the recorded size and SHA-256 digest.

A missing, extra, altered or incomplete graph component blocks candidate startup. This is an at-rest integrity check; the candidate still must pass local OSRM nearest/route checks and the representative coverage suite. It does not replace runtime health checks or explicit registry promotion.

Older graph manifests without `graphIntegrityStatus: "verified"` and a complete `graphFiles` inventory are intentionally rejected for new candidate deployments. Rebuild those graphs with the current build script before deploying them.


## Exact OSRM build/runtime image compatibility

The build resolves the configured OSRM image tag once with Docker and records its immutable local image ID, repository digest (when published), and OCI version label (when available). All extraction, partition, customization and build-time smoke-test containers use that resolved image ID, so a mutable tag cannot change halfway through a graph build.

Before candidate startup, `verify-osrm-image.sh` confirms that the locally available image referenced by the manifest tag still resolves to the recorded image ID. If a repository digest was recorded, it must also be present and match. The candidate container is launched by the immutable image ID, not by the mutable tag.

This is intentionally strict and host-local: build and candidate deployment are expected to run on the same Linux Docker host, where the exact image is present. If the image was pruned or the tag now points to a different build, candidate startup is blocked. Rebuild the graph with the intended OSRM image rather than silently substituting another version. A human-readable OCI version label is recorded for diagnostics but is not used as the compatibility proof; the immutable image ID is authoritative.
