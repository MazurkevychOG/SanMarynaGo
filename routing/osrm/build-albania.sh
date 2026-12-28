#!/usr/bin/env bash
set -euo pipefail

# Build an Albania-wide OSRM MLD graph from the public Geofabrik OSM extract.
# Requirements on the server: Docker Engine with Compose plugin, curl, md5sum.
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
DATA_DIR="$ROOT/data"
BASE_URL="https://download.geofabrik.de/europe/albania"
OSRM_IMAGE="${OSRM_IMAGE:-ghcr.io/project-osrm/osrm-backend:latest}"

mkdir -p "$DATA_DIR"
cd "$DATA_DIR"

echo "Downloading current public Albania OSM extract from Geofabrik…"
curl -fL --retry 3 "$BASE_URL/albania-latest.osm.pbf" -o albania-latest.osm.pbf
curl -fL --retry 3 "$BASE_URL/albania-latest.osm.pbf.md5" -o albania-latest.osm.pbf.md5
md5sum -c albania-latest.osm.pbf.md5

echo "Extracting road network with the OSRM car profile…"
docker run --rm -t -v "$DATA_DIR:/data" "$OSRM_IMAGE" \
  osrm-extract -p /opt/car.lua /data/albania-latest.osm.pbf

echo "Preparing the Multi-Level Dijkstra routing graph…"
docker run --rm -t -v "$DATA_DIR:/data" "$OSRM_IMAGE" \
  osrm-partition /data/albania-latest.osrm
docker run --rm -t -v "$DATA_DIR:/data" "$OSRM_IMAGE" \
  osrm-customize /data/albania-latest.osrm

echo
echo "Graph build complete."
echo "Start the local routing service with:"
echo "  cd \"$ROOT\" && docker compose up -d"
echo "The service will listen on 127.0.0.1:5000 only."
echo "Do not expose port 5000 directly to the public internet."
