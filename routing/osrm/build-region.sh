#!/usr/bin/env bash
set -euo pipefail

# Build an OSRM MLD graph for any Geofabrik OSM extract.
# Example: OSM_REGION_PATH=europe/albania ./build-region.sh
# Example: OSM_REGION_PATH=north-america/us/california ./build-region.sh
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
DATA_DIR="$ROOT/data"
OSM_REGION_PATH="${OSM_REGION_PATH:?Set OSM_REGION_PATH to a Geofabrik region path, e.g. europe/albania}"
OSM_DATASET_NAME="${OSM_DATASET_NAME:-${OSM_REGION_PATH##*/}}"
OSRM_IMAGE="${OSRM_IMAGE:-ghcr.io/project-osrm/osrm-backend:latest}"
BASE_URL="https://download.geofabrik.de/${OSM_REGION_PATH%/}"

if [[ ! "$OSM_REGION_PATH" =~ ^[a-zA-Z0-9_/-]+$ || "$OSM_REGION_PATH" == /* || "$OSM_REGION_PATH" == *".."* ]]; then
  echo "Invalid OSM_REGION_PATH. Use a relative Geofabrik path." >&2
  exit 2
fi
if [[ ! "$OSM_DATASET_NAME" =~ ^[a-zA-Z0-9_-]+$ ]]; then
  echo "Invalid OSM_DATASET_NAME." >&2
  exit 2
fi

mkdir -p "$DATA_DIR"
cd "$DATA_DIR"
PBF_FILE="${OSM_DATASET_NAME}-latest.osm.pbf"

echo "Downloading Geofabrik extract: $OSM_REGION_PATH"
curl -fL --retry 3 "$BASE_URL/${PBF_FILE}" -o "$PBF_FILE"
curl -fL --retry 3 "$BASE_URL/${PBF_FILE}.md5" -o "${PBF_FILE}.md5"
md5sum -c "${PBF_FILE}.md5"

echo "Extracting road network with the OSRM car profile…"
docker run --rm -t -v "$DATA_DIR:/data" "$OSRM_IMAGE" \
  osrm-extract -p /opt/car.lua "/data/$PBF_FILE"

echo "Preparing the Multi-Level Dijkstra routing graph…"
docker run --rm -t -v "$DATA_DIR:/data" "$OSRM_IMAGE" \
  osrm-partition "/data/${OSRM_DATASET_NAME}-latest.osrm"
docker run --rm -t -v "$DATA_DIR:/data" "$OSRM_IMAGE" \
  osrm-customize "/data/${OSRM_DATASET_NAME}-latest.osrm"

echo
echo "Graph build complete for: $OSM_REGION_PATH"
echo "Start the routing service with:"
echo "  cd \"$ROOT\" && OSM_DATASET_NAME=\"$OSRM_DATASET_NAME\" docker compose up -d"
echo "The service listens on 127.0.0.1:5000 only. Do not expose port 5000 directly."
