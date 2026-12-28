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
docker compose up -d --build
curl http://127.0.0.1:8082/health
~~~

The API binds privately to loopback port 8082. Route it through the HTTPS reverse proxy on a dedicated path such as /road-enrichment/. Do not expose the container port directly. Set ALLOWED_ORIGINS to exact SanMarynaGO HTTPS origins.

Request: POST /v1/enrich with { "coordinates": [[lon,lat], ...], "corridorMeters": 60, "maxWarnings": 12 }.
Response: { "warnings": [{ "type": "surface|smoothness|incline", "value": "...", "fromMeters": 0, "toMeters": 100 }] }.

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
