# SanMarynaGO — self-hosted OSRM for Albania

This folder contains the first deployable server package for a self-hosted car-routing engine covering Albania.

## What it does

- Downloads the public Albania OpenStreetMap extract from Geofabrik.
- Verifies the downloaded PBF file using the published MD5 checksum.
- Builds an OSRM road graph using the built-in car profile and the recommended MLD pipeline.
- Starts an OSRM HTTP routing service with Docker Compose.
- Includes a smoke test for a real driving route and turn-by-turn steps.

The OSM extract is currently about 52 MB compressed; the generated routing graph requires additional disk space and RAM. The actual server sizing must be measured during the first build and load test.

## Requirements

- A Linux server or development machine with Docker Engine and the Docker Compose plugin.
- `curl` and `md5sum` for the build.
- `jq` for the route smoke test.
- Sufficient disk space and memory for OSRM preprocessing and runtime.
- Internet access for downloading the Geofabrik extract and OSRM container image.

No OSRM server is deployed by this repository. These files are deployment instructions and configuration only.

## Build the Albania road graph

From this folder on the machine that will host the router:

```bash
chmod +x build-albania.sh
./build-albania.sh
docker compose up -d
docker compose logs -f
```

The build script uses the official OSRM backend container and its MLD preprocessing pipeline. The current image default is `latest` for initial development; before production deployment, pin `OSRM_IMAGE` to a tested version or immutable image digest.

## Test the local service

After the container starts, run the automated smoke test from this folder:

```bash
chmod +x test-route.sh
./test-route.sh
```

By default, it checks `http://127.0.0.1:5000`. To test a different endpoint:

```bash
OSRM_BASE_URL="https://router.example.com" ./test-route.sh
```

The test requests a driving route between Tirana and Vlore and fails unless OSRM returns `code: "Ok"`, a non-empty route, positive distance and duration, and turn-by-turn steps. It prints the distance, estimated duration and step count on success.

For a raw response, you can also use:

```bash
curl "http://127.0.0.1:5000/route/v1/driving/19.8187,41.3275;19.489,40.466?overview=false&steps=true"
```

## Network and security

- Compose binds port 5000 to `127.0.0.1` only. This is intentional; do not publish the raw OSRM port directly.
- For web/iOS/Android clients, put a reverse proxy with HTTPS in front of OSRM.
- Configure the reverse proxy to allow requests only from the SanMarynaGO application origins, enforce rate limits, set request-size/time limits, and expose only the required OSRM endpoints.
- Verify CORS headers from the actual deployed proxy before switching the app to the self-hosted endpoint.
- Add monitoring, backups of deployment configuration, disk-space alerts and a documented update/rollback procedure before production use.

OSRM itself does not provide user accounts, API keys, billing, or application-level abuse protection. Those controls belong in the reverse proxy or an API gateway.

## Updating the map data

Geofabrik publishes regular OSM extracts. To update routing data, download and build a new graph in a separate versioned directory, test it, then switch the running service to the new dataset. Do not overwrite the active graph while the server is using it. Keep the previous graph until the new one passes route smoke tests.

## Licensing and attribution

The road data comes from OpenStreetMap contributors and is available under the Open Database License (ODbL). SanMarynaGO must provide appropriate attribution, for example: `© OpenStreetMap contributors`, and comply with ODbL when distributing derived databases. Geofabrik's extract page provides the regional download and data details.

## Current limitations

- This initial package builds the **car** profile only.
- Pedestrian and bicycle routing require separate OSRM graph builds/profiles and client-side mode support.
- OSRM routes are based on OSM road data, not live traffic. ETA is an estimate.
- No public production server, domain, TLS certificate, reverse proxy, monitoring, or guaranteed uptime is provisioned by this repository.
- This is not yet a replacement for the public OSRM test endpoint in the live app. Switch only after deployment, HTTPS/CORS checks, and real-device route tests succeed.
