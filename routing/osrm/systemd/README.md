# Scheduled OSM refresh on a Linux Docker host

The systemd timer periodically runs the versioned builder. It downloads the current Geofabrik extract, verifies its checksum, records source metadata and SHA-256, builds an isolated graph, and runs a real OSRM route test when OSRM_TEST_COORDINATES is configured. If the PBF digest and OSRM image match a previously validated graph, the build is skipped.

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

The first build can take a long time and requires substantial disk/RAM/CPU. Weekly runs skip the build when the PBF digest and OSRM image have not changed and an existing validated manifest is present.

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

A backend must include `healthCheckCoordinate` in the active registry and be deployed by the labelled candidate script. Existing containers deployed before this feature need a controlled redeployment to receive the labels; the monitor will report them as unmatched rather than guessing which container to restart.
