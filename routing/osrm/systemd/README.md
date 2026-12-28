# Scheduled OSM refresh on a Linux Docker host

The systemd timer periodically runs the versioned builder. It downloads the current Geofabrik extract, verifies its checksum, records source metadata and SHA-256, builds an isolated graph, and runs a real OSRM route test when OSRM_TEST_COORDINATES is configured. If the PBF digest and OSRM image match a previously validated graph, no new graph is built. The builder reports the exact existing graph version so the end-to-end lifecycle can safely reuse it for candidate deployment instead of referring to a removed temporary version directory.

The timer creates a candidate graph only. It never replaces a running router or edits the gateway registry by itself. Promotion is a separate health-checked operation so a bad extract cannot silently replace the active graph.

## Install

1. Deploy the repository to /opt/sanmarynago and create a dedicated osrm user that belongs to the docker group.
2. Create /etc/sanmarynago/osrm-region.env from osrm-region.env.example. Set two known routable coordinates for the selected region and pin OSRM_IMAGE to a tested release/digest.
3. Ensure /var/lib/sanmarynago/osrm exists and is writable by osrm.
4. Copy the service and timer units into /etc/systemd/system, then run:

~~~bash
sudo systemctl daemon-reload
sudo systemctl enable --now sanmarynago-osrm-update.timer
sudo systemctl start sanmarynago-osrm-update.service
sudo systemctl list-timers sanmarynago-osrm-update.timer
~~~

All scheduled and manual graph builds use the same host-wide build queue in the OSRM data directory. If a regional build is already active, the next scheduled run waits rather than starting a second high-memory graph build. The default queue wait limit is 24 hours (`OSRM_BUILD_QUEUE_WAIT_SECONDS`). Build jobs also reserve the remaining CPU/RAM budget after accounting for active labelled regional routers and hold the runtime-allocation lock until the graph build and smoke test finish. Candidate deployment waits for that reservation to be released; live routers continue serving traffic.

The first build can take a long time and requires substantial disk/RAM/CPU. To mark a graph candidate-ready, configure `OSRM_COVERAGE_TESTS_FILE` with at least three representative routes in the service environment. A basic smoke route alone is recorded as `smoke-tested`, not `validated`, and cannot be deployed as a candidate. Weekly runs skip the build only when the PBF digest, OSRM image and a previous passing representative coverage suite are all present. Older smoke-only graphs are rebuilt once to acquire the stronger coverage evidence.

## After a candidate build

Inspect the manifest under /var/lib/sanmarynago/osrm/versions/{dataset}/{version}/manifest.json. Start the graph as a separate OSRM candidate service on a separate local port, confirm its health and route smoke test, prepare a candidate registry entry with the matching graph version and healthCheckCoordinate, then use the gateway promotion script. Keep the previous backend available for rollback.

This is a Linux-host deployment recipe, not a GitHub-hosted build. No host, timer or server is provisioned by committing these unit files.


## Automatic OSRM health monitoring and recovery

The separate monitor timer checks every enabled backend in the Gateway registry once per minute. Candidate deployment adds Docker labels that bind a container to its region ID, graph version and local port. The monitor probes the local OSRM nearest endpoint, starts a stopped matching container, or restarts a running but unresponsive one. A five-minute per-region cooldown prevents repeated restart loops. It refuses ambiguous matches, never changes the live Gateway registry, and leaves persistent failures visible in systemd logs.

Install after the repository and the dedicated `osrm` user are present:

~~~bash
sudo cp /opt/sanmarynago/routing/osrm/systemd/sanmarynago-osrm-monitor.service /etc/systemd/system/
sudo cp /opt/sanmarynago/routing/osrm/systemd/sanmarynago-osrm-monitor.timer /etc/systemd/system/
sudo systemctl daemon-reload
sudo systemctl enable --now sanmarynago-osrm-monitor.timer
sudo systemctl start sanmarynago-osrm-monitor.service
sudo journalctl -u sanmarynago-osrm-monitor.service -n 100 --no-pager
~~~

A backend must include `healthCheckCoordinate` in the active registry and be deployed by the labelled candidate script. Existing containers deployed before this feature need a controlled redeployment to receive the labels; the monitor reports them as unmatched rather than guessing which container to restart.

### Optional administrator notifications

The monitor can POST JSON alerts to an administrator-configured webhook when a region becomes unhealthy, recovers, or remains unavailable for the repeat interval (one hour by default). Without a webhook, alert events remain visible in the systemd journal. Configure it without putting credentials in the repository:

~~~bash
sudo install -d -m 0750 /etc/sanmarynago
sudo install -o root -g osrm -m 0640 /opt/sanmarynago/routing/osrm/systemd/osrm-monitor.env.example /etc/sanmarynago/osrm-monitor.env
sudo nano /etc/sanmarynago/osrm-monitor.env
sudo systemctl start sanmarynago-osrm-monitor.service
sudo journalctl -u sanmarynago-osrm-monitor.service -n 100 --no-pager
~~~

Set `OSRM_ALERT_WEBHOOK_URL` to an HTTPS JSON webhook endpoint and, if required, `OSRM_ALERT_WEBHOOK_BEARER_TOKEN` to its bearer token. Keep the environment file private and never commit real credentials. The webhook receives `source`, `region`, `status`, `detail`, `graphVersion` and `timestamp` fields. Repeated one-minute checks do not spam notifications: an outage transition is sent once, recovery is sent once, and an ongoing outage is repeated only after the configured interval.


## Active graph data freshness checks

A separate read-only checker compares the OSM source timestamp recorded in each enabled active Gateway backend with a configurable freshness window (45 days by default). It verifies that the corresponding immutable graph manifest exists, checks regional and cross-region backends, and reports `fresh`, `stale`, `unknown` or `missing-manifest`. Exit code 1 means at least one active graph is stale; exit code 2 means metadata or its manifest is missing/invalid. It never downloads data, deletes graph files, restarts containers or changes the active registry.

Run it manually:

~~~bash
OSRM_DATA_DIR=/var/lib/sanmarynago/osrm \
ROUTING_REGISTRY_PATH=/opt/sanmarynago/routing/gateway/config/regions.json \
bash /opt/sanmarynago/routing/osrm/check-region-freshness.sh --max-age-days 45
~~~

For machine-readable output add `--json`. The daily systemd timer is installed by the Ubuntu bootstrap but remains disabled until the dedicated `osrm` account and read permissions for the active registry and graph manifests are configured:

~~~bash
sudo systemctl enable --now sanmarynago-osrm-freshness.timer
sudo systemctl start sanmarynago-osrm-freshness.service
sudo journalctl -u sanmarynago-osrm-freshness.service -n 100 --no-pager
~~~

A stale result is an operational warning to run the existing scheduled candidate build, then validate and deploy it through the blue/green route-test and promotion workflow. Freshness alone never authorizes automatic promotion.

## Low-space graph cleanup

A separate daily timer checks the filesystem containing OSRM graphs. If free space is below 20 GiB, it invokes the retention manager to remove only eligible obsolete graph versions until the reserve is met or no more safe candidates remain. The newest three complete versions, active/candidate registry references, and all Docker-mounted versions (including stopped containers) remain protected. Incomplete graph builds and backup repositories are never removed. If protected data prevents reaching the reserve, the service reports the shortfall rather than deleting protected graphs.

The host bootstrap installs the service and timer but leaves the timer disabled. Review the policy in `routing/osrm/README.md`, then enable it:

~~~bash
sudo systemctl enable --now sanmarynago-osrm-reclaim.timer
sudo systemctl start sanmarynago-osrm-reclaim.service
sudo journalctl -u sanmarynago-osrm-reclaim.service -n 100 --no-pager
~~~
