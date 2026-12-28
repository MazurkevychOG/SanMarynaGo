# SanMarynaGO — regional OSRM routing

This folder contains a reusable deployment package for self-hosted OSRM car-routing graphs. It is region-agnostic: choose any region published by Geofabrik, build its graph, then run the same service configuration. The initial Albania deployment is only one configuration, not a limit of the architecture.

## What it does

- Downloads a selected OpenStreetMap PBF extract from Geofabrik.
- Verifies the downloaded file using the published MD5 checksum.
- Builds an OSRM road graph with the built-in car profile and MLD pipeline.
- Starts the selected graph through the same Docker Compose service.
- Provides a smoke test with caller-supplied coordinates.

## Requirements

- Linux server or development machine with Docker Engine and Docker Compose plugin.
- `curl` and `md5sum` for graph building.
- `jq` for route smoke tests.
- Sufficient disk, RAM and CPU for the chosen region and OSRM preprocessing.
- Internet access to download the selected Geofabrik extract and OSRM image.

No OSRM server is deployed by this repository. These files are deployment instructions and configuration only.

## Build any Geofabrik region

Find the required extract path in the Geofabrik download index, then pass its relative path. The dataset name defaults to the final path component but can be overridden.

Example — initial Albania region:

```bash
cd routing/osrm
OSM_REGION_PATH=europe/albania ./build-region.sh
OSRM_DATASET_NAME=albania docker compose up -d
```

Example — another region:

```bash
cd routing/osrm
OSM_REGION_PATH=north-america/us/california ./build-region.sh
OSRM_DATASET_NAME=california docker compose up -d
```

The generic builder downloads `<dataset>-latest.osm.pbf`, verifies its checksum, then runs `osrm-extract`, `osrm-partition` and `osrm-customize`. Override `OSRM_IMAGE` to select the OSRM backend image. The current default is `latest` for development; pin a tested version or immutable digest before production.

`build-albania.sh` remains as a backward-compatible shortcut for the first region. New regions should use `build-region.sh`.

## Test the service

The smoke test is geography-neutral and requires two coordinates in longitude,latitude order:

```bash
OSRM_DATASET_NAME=california docker compose up -d
OSRM_BASE_URL=http://127.0.0.1:5000 \
OSRM_TEST_COORDINATES='-122.4194,37.7749;-122.2711,37.8044' \
./test-route.sh
```

The test fails unless OSRM returns a non-empty route, positive distance and duration, and turn-by-turn steps. It prints distance, estimated duration and step count on success.

## Multi-region deployment strategy

- A single graph can cover a country, state/province or larger Geofabrik region, subject to memory, disk and preprocessing capacity.
- Start with one independently versioned graph per deployment/region. Do not assume a single regional graph can serve the whole world economically.
- Add a routing gateway that resolves a route request to the correct regional backend using origin/destination coverage metadata. Keep this region selection out of the client.
- For cross-region routes, use a deliberately built larger parent extract or a routing backend designed for connected multi-region datasets; do not simply route each half independently.
- Keep region metadata (coverage bounds, dataset ID, source timestamp, graph version, routing profile) in a registry so data refresh and rollback are explicit.
- Reuse the same API contract and client configuration regardless of which regional backend handles a request.

## Network and security

- Compose binds the service to localhost by default. Do not publish the raw OSRM port directly.
- Put an HTTPS reverse proxy or routing gateway in front of OSRM for web/iOS/Android clients.
- Enforce allowed origins, rate limits, request-size/time limits and only expose required OSRM endpoints.
- Add monitoring, disk-space alerts, backup of deployment configuration and documented update/rollback before production.
- OSRM itself does not provide user accounts, API keys, billing or application-level abuse protection; those controls belong in the gateway/proxy.

You can change the bind address and port with `OSRM_BIND_ADDRESS` and `OSRM_PORT`. Keep the default loopback binding unless a secured proxy topology requires otherwise.

## Updating map data

Build a new graph in a separate versioned directory, test it, then switch the active backend. Do not overwrite a graph while OSRM is using it. Keep the previous graph until the new one passes route smoke tests. Record the source extract timestamp and graph version.

## Licensing and attribution

The road data comes from OpenStreetMap contributors and is available under the Open Database License (ODbL). Provide appropriate attribution, for example `© OpenStreetMap contributors`, and comply with ODbL when distributing derived databases. Geofabrik publishes regional extracts and their data details.

## Current limitations

- This package builds the car profile only.
- Pedestrian and bicycle routing need separate profiles/graphs and client-side mode support.
- OSRM routes are based on OSM road data, not live traffic. ETA is an estimate.
- No public production server, domain, TLS certificate, reverse proxy, monitoring or guaranteed uptime is provisioned here.
- Public OSRM Demo remains a development dependency until a self-hosted service is deployed and verified.
