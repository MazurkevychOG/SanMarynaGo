#!/usr/bin/env bash
set -euo pipefail

# Start a parallel OSRM candidate from a previously validated immutable graph.
# This script never edits the live Gateway registry and never replaces a running backend.
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
GATEWAY_DIR="$(cd "$ROOT/../gateway" && pwd)"
DATA_DIR="${OSRM_DATA_DIR:-$ROOT/data}"
usage() {
  cat >&2 <<'USAGE'
Usage:
  deploy-region-candidate.sh REGION_ID DATASET VERSION PORT HTTPS_BASE_URL WEST,SOUTH,EAST,NORTH HEALTH_LON,HEALTH_LAT ORIGIN_LON,ORIGIN_LAT DEST_LON,DEST_LAT [--configure-caddy]

Example:
  ./deploy-region-candidate.sh albania albania 20261228T120000Z 5101 \
    https://routing.example.com/osrm/albania \
    18.0,39.5,21.2,42.8 19.4900,40.4600 19.4900,40.4600 19.5000,40.4700

The graph must already exist and its manifest must report coverageStatus=validated.
HTTPS_BASE_URL must point to a TLS reverse proxy that forwards to this candidate's local port.
The candidate is started locally and a candidate-region.json file is written.
The active Gateway registry is never changed by this command.
Optional --configure-caddy configures Caddy and requires public HTTPS nearest + route checks.
USAGE
  exit 2
}
[[ $# -eq 9 || $# -eq 10 ]] || usage
CONFIGURE_CADDY="${10:-}"
[[ -z "$CONFIGURE_CADDY" || "$CONFIGURE_CADDY" == "--configure-caddy" ]] || usage

REGION_ID="$1"; DATASET="$2"; VERSION="$3"; PORT="$4"; PUBLIC_URL="${5%/}"
BOUNDS="$6"; HEALTH_COORD="$7"; ORIGIN="$8"; DESTINATION="$9"

[[ "$REGION_ID" =~ ^[a-z0-9][a-z0-9-]{1,62}$ ]] || { echo "Invalid REGION_ID." >&2; exit 2; }
[[ "$DATASET" =~ ^[a-zA-Z0-9_-]+$ ]] || { echo "Invalid DATASET." >&2; exit 2; }

# Hold the same dataset lock while validating and mounting the candidate graph.
mkdir -p "$DATA_DIR/.locks"
exec 9>"$DATA_DIR/.locks/$DATASET.lock"
flock -n 9 || { echo "Another build/deploy/retention operation is active for $DATASET." >&2; exit 2; }
[[ "$VERSION" =~ ^[A-Za-z0-9._-]+$ ]] || { echo "Invalid VERSION." >&2; exit 2; }
[[ "$PORT" =~ ^[0-9]+$ ]] && (( PORT >= 1024 && PORT <= 65535 )) || { echo "PORT must be between 1024 and 65535." >&2; exit 2; }
[[ "$PUBLIC_URL" =~ ^https://[^/]+(/[^?#]*)?$ ]] || { echo "HTTPS_BASE_URL must be an HTTPS URL without query or fragment." >&2; exit 2; }

for command in docker curl jq node flock; do
  command -v "$command" >/dev/null 2>&1 || { echo "Missing required command: $command" >&2; exit 2; }
done

[[ -n "${OSRM_COVERAGE_TESTS_FILE:-}" ]] || { echo "Set OSRM_COVERAGE_TESTS_FILE to a JSON suite with at least 3 representative routes." >&2; exit 2; }
node "$ROOT/validate-coverage-suite.mjs" --validate-only "$OSRM_COVERAGE_TESTS_FILE" >/dev/null

# Reject invalid or out-of-region coordinates before reserving resources or starting Docker.
node "$ROOT/validate-region-input.mjs" "$BOUNDS" "$HEALTH_COORD" "$ORIGIN" "$DESTINATION"

BUILD_DIR="$DATA_DIR/versions/$DATASET/$VERSION"
MANIFEST="$BUILD_DIR/manifest.json"
GRAPH_NAME="$(jq -er '.graphVersion' "$MANIFEST")"
GRAPH_IMAGE="$(jq -er '.osrmImage' "$MANIFEST")"
GRAPH_BUILT_AT="$(jq -er '.graphBuiltAt' "$MANIFEST")"
OSM_DATA_TIMESTAMP="$(jq -er '.osmDataTimestamp' "$MANIFEST")"
DATA_SOURCE="$(jq -er '.dataSource' "$MANIFEST")"
DATA_REGION_PATH="$(jq -er '.dataRegionPath' "$MANIFEST")"
COVERAGE_STATUS="$(jq -er '.coverageStatus' "$MANIFEST")"
# Require a structurally valid OSM audit quality result before any candidate container starts.
# "review" is allowed because topology anomalies are advisory, but "blocked" or missing results fail closed.
jq -e '
  .osmAuditQuality as $quality |
  ($quality | type == "object") and
  ($quality.schemaVersion == 1) and
  (($quality.status == "passed") or ($quality.status == "review")) and
  (($quality.blockingIssues | type == "array") and ($quality.blockingIssues | length == 0)) and
  ($quality.advisories | type == "array")
' "$MANIFEST" >/dev/null || {
  echo "Candidate manifest has no valid, non-blocked OSM audit quality result; rebuild or inspect the graph." >&2
  exit 2
}
[[ "$COVERAGE_STATUS" == "validated" ]] || { echo "Graph manifest is not coverage-validated (coverageStatus=$COVERAGE_STATUS)." >&2; exit 2; }
COVERAGE_TEST_COUNT="$(jq -er '.coverageTest.testCount' "$MANIFEST")"
[[ "$COVERAGE_TEST_COUNT" =~ ^[0-9]+$ ]] && (( COVERAGE_TEST_COUNT >= 3 )) || { echo "Candidate requires at least 3 passing representative coverage routes in its manifest." >&2; exit 2; }
[[ "$(jq -er '.coverageTest.status' "$MANIFEST")" == "passed" ]] || { echo "Coverage suite did not pass." >&2; exit 2; }
jq -e '.coverageTest.requiredTypes as $types | ($types | type == "array") and all(["urban","rural","inter-settlement"][]; . as $type | $types | index($type) != null)' "$MANIFEST" >/dev/null || { echo "Candidate manifest is missing required urban, rural or inter-settlement corridor evidence." >&2; exit 2; }
[[ -s "$BUILD_DIR/$GRAPH_NAME.osrm" ]] || { echo "Graph file missing: $BUILD_DIR/$GRAPH_NAME.osrm" >&2; exit 2; }
[[ "$DATA_SOURCE" == "geofabrik" ]] || { echo "Unsupported dataSource in manifest: $DATA_SOURCE" >&2; exit 2; }

IFS=',' read -r WEST SOUTH EAST NORTH <<< "$BOUNDS"
IFS=',' read -r HEALTH_LON HEALTH_LAT <<< "$HEALTH_COORD"
IFS=',' read -r ORIGIN_LON ORIGIN_LAT <<< "$ORIGIN"
[[ -n "${WEST:-}" && -n "${SOUTH:-}" && -n "${EAST:-}" && -n "${NORTH:-}" && -n "${HEALTH_LON:-}" && -n "${HEALTH_LAT:-}" ]] || usage
# The strict registry validator performs complete numeric/range and bounds checks.

# Serialize the capacity check and container start so concurrent deployments
# cannot claim the same remaining CPU/RAM budget.
RUNTIME_LOCK_DIR="${OSRM_RUNTIME_LOCK_DIR:-/run/lock}"
mkdir -p "$RUNTIME_LOCK_DIR"
exec 8>"$RUNTIME_LOCK_DIR/sanmarynago-osrm-runtime-allocation.lock"
flock -x 8
echo "Allocating a non-overcommitted OSRM runtime slice…"
eval "$(bash "$ROOT/allocate-runtime-resources.sh" "$REGION_ID")"

CONTAINER_NAME="sanmarynago-osrm-${REGION_ID}-candidate"
if docker container inspect "$CONTAINER_NAME" >/dev/null 2>&1; then
  echo "Candidate container already exists: $CONTAINER_NAME (refusing to replace it)." >&2
  exit 2
fi
docker run -d --name "$CONTAINER_NAME" --restart unless-stopped \
  --label "com.sanmarynago.role=osrm-region" \
  --label "com.sanmarynago.region-id=$REGION_ID" \
  --label "com.sanmarynago.graph-version=$GRAPH_NAME" \
  --label "com.sanmarynago.local-port=$PORT" \
  --label "com.sanmarynago.runtime-threads=$OSRM_ALLOCATED_THREADS" \
  --label "com.sanmarynago.runtime-cpus=$OSRM_ALLOCATED_CPUS" \
  --label "com.sanmarynago.runtime-memory-bytes=$OSRM_ALLOCATED_MEMORY_BYTES" \
  --cpus="$OSRM_ALLOCATED_CPUS" --memory="$OSRM_ALLOCATED_MEMORY_BYTES" \
  -p "127.0.0.1:$PORT:5000" -v "$BUILD_DIR:/data:ro" "$GRAPH_IMAGE" \
  osrm-routed --threads "$OSRM_ALLOCATED_THREADS" --algorithm mld "/data/$GRAPH_NAME.osrm" >/dev/null
flock -u 8

cleanup_on_failure() {
  if [[ "${CANDIDATE_READY:-false}" != true ]]; then
    docker logs --tail 80 "$CONTAINER_NAME" >&2 || true
    docker rm -f "$CONTAINER_NAME" >/dev/null 2>&1 || true
  fi
}
CADDY_CONFIGURED=false
cleanup_candidate_route() {
  if [[ "$CADDY_CONFIGURED" == true ]]; then
    rm -f "${CADDY_OSRM_SNIPPET_DIR:-/etc/caddy/sanmarynago/osrm}/$REGION_ID.caddy"
    caddy reload --config "${CADDYFILE:-/etc/caddy/Caddyfile}" --adapter caddyfile >/dev/null 2>&1 || true
  fi
}
trap 'cleanup_candidate_route; cleanup_on_failure' EXIT

LOCAL_URL="http://127.0.0.1:$PORT"
READY=false
for _ in $(seq 1 60); do
  if curl -fsS --max-time 3 "$LOCAL_URL/nearest/v1/driving/$HEALTH_COORD?number=1" | jq -e '.code == "Ok" and (.waypoints | length > 0)' >/dev/null; then
    READY=true; break
  fi
  sleep 2
done
[[ "$READY" == true ]] || { echo "Candidate OSRM did not become ready at health coordinate $HEALTH_COORD." >&2; exit 1; }

OSRM_BASE_URL="$LOCAL_URL" OSRM_TEST_COORDINATES="$ORIGIN;$DESTINATION" "$ROOT/test-route.sh"
node "$ROOT/validate-coverage-suite.mjs" "$LOCAL_URL" "$OSRM_COVERAGE_TESTS_FILE" >/dev/null

if [[ "$CONFIGURE_CADDY" == "--configure-caddy" ]]; then
  DEPLOY_ROOT="$(cd "$ROOT/../deployment" && pwd)"
  bash "$DEPLOY_ROOT/configure-caddy-osrm-region.sh" "$REGION_ID" "$PORT"
  CADDY_CONFIGURED=true
  echo "== Verify candidate through public HTTPS reverse proxy =="
  curl -fsS --retry 10 --retry-delay 2 --retry-connrefused --max-time 10 \
    "$PUBLIC_URL/nearest/v1/driving/$HEALTH_COORD?number=1" | jq -e '.code == "Ok" and (.waypoints | length > 0)' >/dev/null
  OSRM_BASE_URL="$PUBLIC_URL" OSRM_TEST_COORDINATES="$ORIGIN;$DESTINATION" "$ROOT/test-route.sh"
  if [[ -n "${OSRM_COVERAGE_TESTS_FILE:-}" ]]; then
    node "$ROOT/validate-coverage-suite.mjs" "$PUBLIC_URL" "$OSRM_COVERAGE_TESTS_FILE" >/dev/null
  fi
fi
CHECKED_AT="$(date -u +%Y-%m-%dT%H:%M:%SZ)"
CANDIDATE_FILE="$GATEWAY_DIR/candidate-$REGION_ID.json"
mkdir -p "$GATEWAY_DIR"
CANDIDATE_TEMP="$(mktemp "$GATEWAY_DIR/.candidate-$REGION_ID.XXXXXX")"
TEMP_REGISTRY="$(mktemp)"
trap 'rm -f "$TEMP_REGISTRY" "${CANDIDATE_TEMP:-}"; cleanup_candidate_route; cleanup_on_failure' EXIT

jq -n \
  --arg id "$REGION_ID" --arg baseUrl "$PUBLIC_URL" \
  --arg dataSource "$DATA_SOURCE" --arg dataRegionPath "$DATA_REGION_PATH" \
  --arg osmDataTimestamp "$OSM_DATA_TIMESTAMP" --arg graphVersion "$GRAPH_NAME" \
  --arg graphBuiltAt "$GRAPH_BUILT_AT" --arg checkedAt "$CHECKED_AT" \
  --argjson bounds "[$WEST,$SOUTH,$EAST,$NORTH]" \
  --argjson healthCoordinate "[$HEALTH_LON,$HEALTH_LAT]" \
  --argjson smokeCoordinate "[$ORIGIN_LON,$ORIGIN_LAT]" \
  --slurpfile coverageTest "$MANIFEST" \
  '{
    id:$id, baseUrl:$baseUrl, bounds:$bounds, enabled:true,
    dataSource:$dataSource, dataRegionPath:$dataRegionPath,
    osmDataTimestamp:$osmDataTimestamp, graphVersion:$graphVersion,
    graphBuiltAt:$graphBuiltAt, coverageStatus:"validated",
    smokeTest:{status:"passed",checkedAt:$checkedAt,coordinate:$smokeCoordinate},
    coverageTest:$coverageTest[0].coverageTest,
    healthCheckCoordinate:$healthCoordinate
  }' > "$CANDIDATE_TEMP"

# Validate the staged candidate in strict mode together with the existing registry when present.
REGISTRY="$GATEWAY_DIR/config/regions.json"
if [[ -f "$REGISTRY" ]]; then
  jq --slurpfile candidate "$CANDIDATE_TEMP" \
    '.regions as $regions | {regions: ($regions + [$candidate[0]]), crossRegion: .crossRegion}' \
    "$REGISTRY" > "$TEMP_REGISTRY"
else
  jq -n --slurpfile candidate "$CANDIDATE_TEMP" '{regions:[$candidate[0]],crossRegion:null}' > "$TEMP_REGISTRY"
fi
node "$GATEWAY_DIR/validate-registry.mjs" "$TEMP_REGISTRY" --strict

# Publish the candidate file atomically only after all validation succeeds.
mv -f "$CANDIDATE_TEMP" "$CANDIDATE_FILE"
CANDIDATE_READY=true
trap - EXIT
rm -f "$TEMP_REGISTRY"
echo
echo "Candidate OSRM is running: $CONTAINER_NAME"
echo "Local backend: $LOCAL_URL"
echo "Candidate registry entry: $CANDIDATE_FILE"
echo "Candidate passed local nearest and route tests and strict registry validation."
echo "No live Gateway registry was changed."
if [[ "$CONFIGURE_CADDY" == "--configure-caddy" ]]; then
  echo "Caddy route and public HTTPS nearest + route tests passed."
else
  echo "Next: configure HTTPS reverse proxy for $PUBLIC_URL -> $LOCAL_URL, verify it externally, then register/promote the candidate using the Gateway rollout procedure."
fi
