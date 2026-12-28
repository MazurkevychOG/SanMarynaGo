#!/usr/bin/env bash
set -euo pipefail
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
DATASET="${OSM_DATASET_NAME:-albania}"
REGION_PATH="${OSM_REGION_PATH:-europe/albania}"
OUTPUT_DIR="${ROAD_DATA_DIR:-$ROOT/data/$DATASET}"
BASE_URL="https://download.geofabrik.de/${REGION_PATH%/}"
command -v osmium >/dev/null 2>&1 || { echo "osmium-tool is required on the Linux build host." >&2; exit 2; }
command -v curl >/dev/null 2>&1 && command -v sha256sum >/dev/null 2>&1 || { echo "curl and sha256sum are required." >&2; exit 2; }
[[ "$REGION_PATH" =~ ^[a-zA-Z0-9_/-]+$ && "$REGION_PATH" != /* && "$REGION_PATH" != *".."* ]] || { echo "Invalid OSM_REGION_PATH." >&2; exit 2; }
[[ "$DATASET" =~ ^[a-zA-Z0-9_-]+$ ]] || { echo "Invalid OSM_DATASET_NAME." >&2; exit 2; }
mkdir -p "$OUTPUT_DIR"
TMP="$(mktemp -d "$OUTPUT_DIR/.build.XXXXXX")"
trap 'rm -rf "$TMP"' EXIT
curl -fL --retry 3 "$BASE_URL/$DATASET-latest.osm.pbf" -o "$TMP/source.osm.pbf"
curl -fL --retry 3 "$BASE_URL/$DATASET-latest.osm.pbf.md5" -o "$TMP/source.md5"
EXPECTED="$(awk '{print $1}' "$TMP/source.md5")"
ACTUAL="$(md5sum "$TMP/source.osm.pbf" | awk '{print $1}')"
[[ "$EXPECTED" == "$ACTUAL" ]] || { echo "Geofabrik MD5 verification failed." >&2; exit 1; }
SHA="$(sha256sum "$TMP/source.osm.pbf" | awk '{print $1}')"
LAST_MODIFIED="$(curl -fsSIL "$BASE_URL/$DATASET-latest.osm.pbf" 2>/dev/null | awk 'BEGIN{IGNORECASE=1} /^Last-Modified:/ {sub(/\r$/,""); sub(/^[^:]*:[[:space:]]*/,""); value=$0} END{print value}')"
osmium tags-filter "$TMP/source.osm.pbf" w/highway -o "$TMP/roads.osm.pbf" --overwrite
osmium export "$TMP/roads.osm.pbf" --geometry-types=linestring -f geojsonseq -o "$TMP/roads.geojsonseq" --overwrite
[[ -s "$TMP/roads.geojsonseq" ]] || { echo "Road export is empty; keeping previous data unchanged." >&2; exit 1; }
mv "$TMP/roads.geojsonseq" "$OUTPUT_DIR/roads.geojsonseq"
cat > "$OUTPUT_DIR/manifest.json" <<EOF
{
  "dataset": "$DATASET",
  "regionPath": "$REGION_PATH",
  "source": "Geofabrik / OpenStreetMap",
  "sourceLastModified": "$LAST_MODIFIED",
  "sourceSha256": "$SHA",
  "builtAt": "$(date -u +%Y-%m-%dT%H:%M:%SZ)",
  "format": "GeoJSON Text Sequences",
  "file": "roads.geojsonseq"
}
EOF
echo "Road enrichment data ready: $OUTPUT_DIR/roads.geojsonseq"
