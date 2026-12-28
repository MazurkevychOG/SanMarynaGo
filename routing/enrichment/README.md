# SanMarynaGO — OSM road enrichment

An optional self-hosted service that returns advisory route warnings for tagged road surfaces, smoothness and inclines. It is separate from OSRM route calculation and does not alter the active Gateway or production site.

## Data source and cost

- OpenStreetMap road-way tags, downloaded as a Geofabrik regional PBF extract.
- No paid API key or per-request external API is required.
- OSM attribution and ODbL obligations apply. Display © OpenStreetMap contributors in the product and comply with ODbL when distributing derived datasets.
- Not live road-condition reporting. Missing tags mean unknown, not confirmed good condition.

## Build Albania road data

On a Linux build host with osmium-tool, curl, md5sum and sha256sum:

~~~bash
cd routing/enrichment
OSM_REGION_PATH=europe/albania OSM_DATASET_NAME=albania bash build-road-data.sh
~~~

The script verifies Geofabrik MD5, records SHA-256 and source timestamp, extracts highway ways and exports GeoJSON Text Sequences into data/albania/. Generated regional data is not committed to Git. Refresh periodically (weekly is a reasonable starting point).

## Run the API

~~~bash
docker compose -p sanmarynago-enrichment up -d --build
curl http://127.0.0.1:8082/health
~~~

Example Nginx location (the trailing slash on `proxy_pass` removes the public path prefix):

~~~nginx
location /road-enrichment/ {
    proxy_pass http://127.0.0.1:8082/;
    proxy_http_version 1.1;
    proxy_set_header Host $host;
    proxy_set_header X-Real-IP $remote_addr;
    proxy_set_header X-Forwarded-For $proxy_add_x_forwarded_for;
    proxy_set_header X-Forwarded-Proto $scheme;
}
~~~

The API binds privately to loopback port 8082. Route it through the HTTPS reverse proxy on a dedicated path such as /road-enrichment/ and strip that prefix before proxying to the API's /v1/enrich path. Do not expose the container port directly. Set ALLOWED_ORIGINS to exact SanMarynaGO HTTPS origins.

Request: POST /v1/enrich with { "coordinates": [[lon,lat], ...], "corridorMeters": 60, "maxWarnings": 12 }.
Response: { "warnings": [{ "type": "surface|smoothness|incline", "value": "...", "sourceId": "way/123", "matchDistanceMeters": 8, "fromMeters": 0, "toMeters": 100 }] }. A warning is emitted only when the nearest matched road feature has an OSM element ID; the source ID and match distance are retained for traceability. GET /health also reports the loaded dataset version, build timestamp and source checksum when the manifest is available.


## One-command deployment on the OSRM host

The enrichment API is designed to run beside the regional OSRM containers on the same Linux Docker host. It has its own loopback port and does not consume the OSRM routing port.

Requirements on that host: Docker Engine with Compose v2, `osmium-tool`, curl, md5sum and sha256sum. On Debian/Ubuntu, install the data extractor with:

~~~bash
sudo apt-get update
sudo apt-get install -y osmium-tool
~~~

Copy the repository to a stable path on the server and configure the service:

~~~bash
cd routing/enrichment
cp .env.example .env
~~~

Edit `.env` and replace the placeholder with the exact HTTPS origin of the SanMarynaGO site (scheme and host only, no path). Then run:

~~~bash
set -a
. ./.env
set +a
sudo --preserve-env=ALLOWED_ORIGINS,OSM_DATASET_NAME,OSM_REGION_PATH,ROAD_ENRICHMENT_PORT bash deploy-road-enrichment.sh
~~~

The deploy script downloads and checksum-verifies the regional extract, builds the compact road data, rebuilds the container, and checks `/health`. If the data build fails, it stops before replacing the running API container. The service binds only to loopback; add a reverse-proxy location from `/road-enrichment/` to `127.0.0.1:8082` over HTTPS. The reverse proxy must strip the `/road-enrichment` prefix so that the API receives `/v1/enrich`.

### Weekly automatic refresh

Install the systemd timer:

~~~bash
sudo bash install-systemd.sh
sudo nano /etc/sanmaryna/road-enrichment.env
~~~

Set the exact `ALLOWED_ORIGINS` and desired region values in that environment file. Run the initial deployment once manually, then enable the timer:

~~~bash
sudo systemctl enable --now sanmarynago-road-enrichment.timer
systemctl list-timers sanmarynago-road-enrichment.timer
journalctl -u sanmarynago-road-enrichment.service
~~~

The timer starts a weekly build at 03:30 server time with up to one hour of randomized delay. The API container is recreated only after the new data export succeeds. If the build or health check fails, inspect the systemd journal and Docker logs. No automatic OSRM graph rebuild or Gateway promotion is performed by this timer.

The systemd installer assumes the repository is in a stable path without spaces or shell-special characters. If you move the repository, rerun `install-systemd.sh` to regenerate the unit path.

## Limits and caveats

- 2–180 route points, 10–100 m corridor, at most 12 warnings, 64 KiB request body.
- In-memory spatial grid index; no database or external request per route.
- Client applies its own allow-list before displaying warnings.
- Matching uses the nearest tagged road segment in the corridor. Dense parallel roads can produce approximate matches; warnings are advisory.
- CI uses synthetic fixtures. The first real Albania data build and API deployment have not yet been run on a host.

## Connect Navigation

Set before the Navigation page script loads:

~~~js
window.SANMARYNA_ROAD_ENRICHMENT_URL = 'https://YOUR_HOST/road-enrichment/v1/enrich';
~~~

The Navigation client adapter already supports this endpoint and silently skips unavailable enrichment so route guidance continues.
