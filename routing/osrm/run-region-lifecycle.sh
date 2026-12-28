#!/usr/bin/env bash
set -euo pipefail

# Orchestrate the regional data lifecycle up to a verified parallel candidate.
# Deliberately does NOT promote traffic: HTTPS proxy and external checks require
# host-specific configuration and a human-approved rollout.
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
usage() {
  cat >&2 <<'USAGE'
Usage:
  run-region-lifecycle.sh REGION_ID DATASET OSM_REGION_PATH VERSION PORT HTTPS_BASE_URL WEST,SOUTH,EAST,NORTH HEALTH_LON,HEALTH_LAT ORIGIN_LON,ORIGIN_LAT DEST_LON,DEST_LAT [--configure-caddy]

Example:
  ./run-region-lifecycle.sh albania albania europe/albania 20261228T183000Z 5101 \
    https://routing.example.com/osrm/albania \
    18.0,39.5,21.2,42.8 19.4900,40.4600 19.4900,40.4600 19.5000,40.4700

Requires a Linux Docker host, curl, jq, node, and a pinned OSRM_IMAGE for production.
HTTPS_BASE_URL must be configured on a TLS reverse proxy to the candidate's local port.
This command builds and tests a new graph, then starts a parallel candidate.
It NEVER edits the active Gateway registry or switches live traffic.
USAGE
  exit 2
}
[[ $# -eq 10 || $# -eq 11 ]] || usage
CONFIGURE_CADDY="${11:-}"
[[ -z "$CONFIGURE_CADDY" || "$CONFIGURE_CADDY" == "--configure-caddy" ]] || usage

REGION_ID="$1"
DATASET="$2"
OSM_REGION_PATH="$3"
VERSION="$4"
PORT="$5"
HTTPS_BASE_URL="$6"
BOUNDS="$7"
HEALTH_COORD="$8"
ORIGIN="$9"
DESTINATION="${10}"

[[ "$REGION_ID" =~ ^[a-z0-9][a-z0-9-]{1,62}$ ]] || { echo "Invalid REGION_ID." >&2; exit 2; }
[[ "$DATASET" =~ ^[a-zA-Z0-9_-]+$ ]] || { echo "Invalid DATASET." >&2; exit 2; }
[[ "$VERSION" =~ ^[A-Za-z0-9._-]+$ ]] || { echo "Invalid VERSION." >&2; exit 2; }
[[ "$PORT" =~ ^[0-9]+$ ]] && (( PORT >= 1024 && PORT <= 65535 )) || { echo "PORT must be between 1024 and 65535." >&2; exit 2; }

[[ -n "${OSRM_COVERAGE_TESTS_FILE:-}" ]] || { echo "Set OSRM_COVERAGE_TESTS_FILE to a JSON suite with at least 3 representative routes." >&2; exit 2; }
node "$ROOT/validate-coverage-suite.mjs" --validate-only "$OSRM_COVERAGE_TESTS_FILE" >/dev/null

for command in docker curl jq node; do
  command -v "$command" >/dev/null 2>&1 || { echo "Missing required command: $command" >&2; exit 2; }
done

export OSM_REGION_PATH OSM_DATASET_NAME="$DATASET" OSM_DATA_VERSION="$VERSION"
export OSRM_TEST_COORDINATES="$ORIGIN;$DESTINATION"
BUILD_RESULT_FILE="$(mktemp)"
trap 'rm -f "$BUILD_RESULT_FILE" "${BUILD_RESULT_FILE}.tmp"' EXIT
export OSRM_BUILD_RESULT_FILE="$BUILD_RESULT_FILE"
echo "== Step 1/2: download, checksum, build and route-test immutable graph =="
"$ROOT/build-region.sh"

# The builder reports either a freshly built graph or the exact existing
# validated graph it reused. This avoids trying to deploy a version directory
# that was intentionally removed during the no-change optimization.
BUILD_STATUS="$(jq -er '.status' "$BUILD_RESULT_FILE")"
case "$BUILD_STATUS" in
  built|unchanged) ;;
  *) echo "Unexpected graph build result: $BUILD_STATUS" >&2; exit 2 ;;
esac
VERSION="$(jq -er '.version' "$BUILD_RESULT_FILE")"
GRAPH_VERSION="$(jq -er '.graphVersion' "$BUILD_RESULT_FILE")"
[[ "$VERSION" =~ ^[A-Za-z0-9._-]+$ && "$GRAPH_VERSION" =~ ^[A-Za-z0-9._-]+$ ]] || {
  echo "Builder returned an invalid graph version." >&2; exit 2;
}
EXPECTED_MANIFEST="${OSRM_DATA_DIR:-$ROOT/data}/versions/$DATASET/$VERSION/manifest.json"
"$ROOT/check-built-graph.sh" "$EXPECTED_MANIFEST"
echo "Resolved graph version: $GRAPH_VERSION ($BUILD_STATUS)"

echo
echo "== Step 2/2: start parallel candidate and validate its local route =="
"$ROOT/deploy-region-candidate.sh" "$REGION_ID" "$DATASET" "$VERSION" "$PORT" \
  "$HTTPS_BASE_URL" "$BOUNDS" "$HEALTH_COORD" "$ORIGIN" "$DESTINATION" ${CONFIGURE_CADDY:+"$CONFIGURE_CADDY"}

echo
echo "Candidate lifecycle completed successfully."
if [[ "$CONFIGURE_CADDY" == "--configure-caddy" ]]; then
  echo "Caddy route and public HTTPS nearest + route checks passed."
else
  echo "Next: verify the HTTPS reverse proxy externally, then use the Gateway promotion procedure."
fi
echo "The active registry and existing production routes were not changed."
