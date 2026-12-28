#!/usr/bin/env bash
set -euo pipefail
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
DATASET="${OSM_DATASET_NAME:-albania}"
REGION_PATH="${OSM_REGION_PATH:-europe/albania}"
PORT="${ROAD_ENRICHMENT_PORT:-8082}"
[[ "$DATASET" =~ ^[a-zA-Z0-9_-]+$ ]] || { echo "Invalid OSM_DATASET_NAME." >&2; exit 2; }
[[ "$PORT" =~ ^[0-9]+$ ]] && (( PORT >= 1024 && PORT <= 65535 )) || { echo "ROAD_ENRICHMENT_PORT must be between 1024 and 65535." >&2; exit 2; }
[[ -n "${ALLOWED_ORIGINS:-}" ]] || { echo "Set ALLOWED_ORIGINS to the exact HTTPS origin(s) of the SanMarynaGO site." >&2; exit 2; }
IFS=',' read -r -a ORIGINS <<< "$ALLOWED_ORIGINS"
for origin in "${ORIGINS[@]}"; do
  [[ "$origin" =~ ^https://[A-Za-z0-9.-]+(:[0-9]+)?$ && "$origin" != *YOUR-* ]] || {
    echo "Invalid ALLOWED_ORIGINS entry: $origin (use an exact HTTPS origin without a path)." >&2
    exit 2
  }
done
for command in docker curl osmium md5sum sha256sum; do
  command -v "$command" >/dev/null 2>&1 || { echo "Missing required command: $command" >&2; exit 2; }
done
docker compose version >/dev/null 2>&1 || { echo "Docker Compose v2 is required (docker compose)." >&2; exit 2; }
export OSM_DATASET_NAME="$DATASET" OSM_REGION_PATH="$REGION_PATH" ROAD_DATASET="$DATASET" ROAD_ENRICHMENT_PORT="$PORT"
cd "$ROOT"
echo "== Step 1/3: build and verify OpenStreetMap road data =="
bash "$ROOT/build-road-data.sh"
echo
echo "== Step 2/3: build and restart the local enrichment API =="
docker compose -p sanmarynago-enrichment up -d --build --force-recreate road-enrichment
echo
echo "== Step 3/3: verify local API health =="
READY=false
for _ in $(seq 1 30); do
  if curl -fsS --max-time 3 "http://127.0.0.1:$PORT/health" | grep -q '"status":"ok"'; then READY=true; break; fi
  sleep 2
done
if [[ "$READY" != true ]]; then
  docker compose -p sanmarynago-enrichment logs --tail 100 road-enrichment >&2 || true
  echo "Road enrichment API did not become healthy." >&2
  exit 1
fi
echo
echo "Road enrichment is running on 127.0.0.1:$PORT."
echo "Configure the HTTPS reverse proxy to forward /road-enrichment/ to this port."
echo "A successful data build is required before the running container is recreated."
