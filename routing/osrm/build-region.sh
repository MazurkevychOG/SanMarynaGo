#!/usr/bin/env bash
set -euo pipefail

# Build an immutable, versioned OSRM MLD graph. Never overwrite a graph used by a running service.
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
DATA_DIR="${OSRM_DATA_DIR:-$ROOT/data}"
OSM_REGION_PATH="${OSM_REGION_PATH:?Set OSM_REGION_PATH, e.g. europe/albania}"
OSM_DATASET_NAME="${OSM_DATASET_NAME:-${OSM_REGION_PATH##*/}}"
OSRM_IMAGE="${OSRM_IMAGE:-ghcr.io/project-osrm/osrm-backend:latest}"
if [[ "${REQUIRE_PINNED_OSRM_IMAGE:-false}" == true && "$OSRM_IMAGE" =~ :latest$ ]]; then
  echo "Scheduled production builds require OSRM_IMAGE pinned to a tested tag or immutable digest." >&2; exit 2
fi
KEEP_PBF="${KEEP_PBF:-false}"
BASE_URL="https://download.geofabrik.de/${OSM_REGION_PATH%/}"

if [[ ! "$OSM_REGION_PATH" =~ ^[a-zA-Z0-9_/-]+$ || "$OSM_REGION_PATH" == /* || "$OSM_REGION_PATH" == *".."* ]]; then
  echo "Invalid OSM_REGION_PATH. Use a relative Geofabrik path." >&2; exit 2
fi
if [[ ! "$OSM_DATASET_NAME" =~ ^[a-zA-Z0-9_-]+$ ]]; then echo "Invalid OSM_DATASET_NAME." >&2; exit 2; fi

# Validate route coordinates before acquiring locks, reserving host capacity or downloading data.
if [[ -n "${OSRM_TEST_COORDINATES:-}" ]]; then
  node "$ROOT/validate-route-coordinates.mjs" "$OSRM_TEST_COORDINATES"
fi
if [[ -n "${OSRM_COVERAGE_TESTS_FILE:-}" ]]; then
  [[ -n "${OSRM_TEST_COORDINATES:-}" ]] || { echo "Coverage suite requires OSRM_TEST_COORDINATES for the baseline smoke test." >&2; exit 2; }
  [[ -f "$OSRM_COVERAGE_TESTS_FILE" && ! -L "$OSRM_COVERAGE_TESTS_FILE" ]] || { echo "Coverage suite file must exist and must not be a symlink." >&2; exit 2; }
  node "$ROOT/validate-coverage-suite.mjs" --validate-only "$OSRM_COVERAGE_TESTS_FILE" >/dev/null
fi

# Queue all graph builds host-wide, then take the dataset lock used by
# retention/deployment. The queue slot is held until this entire build exits.
source "$ROOT/build-queue.sh"
osrm_acquire_build_queue_lock "$DATA_DIR" "${OSRM_BUILD_QUEUE_WAIT_SECONDS:-86400}"

mkdir -p "$DATA_DIR/.locks"
exec 9>"$DATA_DIR/.locks/$OSM_DATASET_NAME.lock"
flock -n 9 || { echo "Another build/deploy/retention operation is active for $OSM_DATASET_NAME." >&2; exit 2; }

# Coordinate with candidate deployments. Keep this lock for the full build and
# smoke test so a new runtime cannot consume the RAM/CPU reserved for this job.
RUNTIME_LOCK_DIR="${OSRM_RUNTIME_LOCK_DIR:-/run/lock}"
mkdir -p "$RUNTIME_LOCK_DIR"
exec 8>"$RUNTIME_LOCK_DIR/sanmarynago-osrm-runtime-allocation.lock"
flock -x 8

VERSION="${OSM_DATA_VERSION:-$(date -u +%Y%m%dT%H%M%SZ)}"
if [[ ! "$VERSION" =~ ^[A-Za-z0-9._-]+$ ]]; then echo "Invalid OSM_DATA_VERSION." >&2; exit 2; fi
VERSION_ROOT="$DATA_DIR/versions/$OSM_DATASET_NAME"
BUILD_DIR="$VERSION_ROOT/$VERSION"
PBF_FILE="$BUILD_DIR/$OSM_DATASET_NAME-latest.osm.pbf"
RAW_GRAPH_NAME="$OSM_DATASET_NAME-latest"
GRAPH_NAME="$OSM_DATASET_NAME-$VERSION"
GRAPH_PATH="$BUILD_DIR/$GRAPH_NAME.osrm"

RESOURCE_ESTIMATOR="$ROOT/estimate-region-resources.sh"
if [[ -f "$RESOURCE_ESTIMATOR" ]]; then
  bash "$RESOURCE_ESTIMATOR" "$BASE_URL/$OSM_DATASET_NAME-latest.osm.pbf" "$DATA_DIR"
else
  echo "Resource estimator is missing; refusing to download an extract without a pre-download capacity check." >&2
  exit 2
fi

echo "Reserving build capacity after accounting for active regional routers…"
eval "$(bash "$ROOT/allocate-runtime-resources.sh" "build-job")"
OSRM_BUILD_THREADS="$OSRM_ALLOCATED_THREADS"
OSRM_BUILD_CPUS="$OSRM_ALLOCATED_CPUS"
OSRM_BUILD_MEMORY_BYTES="$OSRM_ALLOCATED_MEMORY_BYTES"
OSRM_RUNTIME_THREADS="$OSRM_ALLOCATED_THREADS"
OSRM_RUNTIME_CPUS="$OSRM_ALLOCATED_CPUS"
OSRM_RUNTIME_MEMORY_BYTES="$OSRM_ALLOCATED_MEMORY_BYTES"
export OSRM_BUILD_THREADS OSRM_BUILD_CPUS OSRM_BUILD_MEMORY_BYTES
export OSRM_RUNTIME_THREADS OSRM_RUNTIME_CPUS OSRM_RUNTIME_MEMORY_BYTES
echo "[BUILD RESERVATION] $OSRM_BUILD_THREADS thread(s), $OSRM_BUILD_CPUS CPU(s), $OSRM_BUILD_MEMORY_BYTES bytes."

mkdir -p "$VERSION_ROOT"
if [[ -e "$BUILD_DIR" ]]; then echo "Version already exists: $BUILD_DIR (refusing to overwrite)." >&2; exit 2; fi
mkdir -p "$BUILD_DIR"
printf 'null\n' > "$BUILD_DIR/coverage-test.json"
printf 'null\n' > "$BUILD_DIR/osm-connectivity-report.json"
printf 'null\n' > "$BUILD_DIR/osm-audit-quality.json"
printf 'null\n' > "$BUILD_DIR/baseline-comparison.json"
cleanup() { if [[ "${BUILD_OK:-false}" != true ]]; then echo "Build failed; incomplete staging directory retained for diagnosis: $BUILD_DIR" >&2; fi; }
trap cleanup EXIT

echo "Downloading Geofabrik extract: $OSM_REGION_PATH"
curl -fL --retry 3 "$BASE_URL/$OSM_DATASET_NAME-latest.osm.pbf" -o "$PBF_FILE"
curl -fL --retry 3 "$BASE_URL/$OSM_DATASET_NAME-latest.osm.pbf.md5" -o "$PBF_FILE.md5"
(cd "$BUILD_DIR" && md5sum -c "$OSM_DATASET_NAME-latest.osm.pbf.md5")
PBF_SHA256="$(sha256sum "$PBF_FILE" | awk '{print $1}')"

echo "Auditing OSM road endpoint connectivity (read-only)…"
python3 "$ROOT/audit-osm-connectivity.py" "$PBF_FILE" "$BUILD_DIR/osm-connectivity-report.json"
python3 "$ROOT/validate-osm-audit-report.py" "$BUILD_DIR/osm-connectivity-report.json" "$BUILD_DIR/osm-audit-quality.json"

# Resolve the mutable tag once, then use its immutable image ID for every OSRM phase.
docker pull "$OSRM_IMAGE"
OSRM_IMAGE_ID="$(docker image inspect "$OSRM_IMAGE" --format '{{.Id}}')"
[[ "$OSRM_IMAGE_ID" =~ ^sha256:[a-f0-9]{64}$ ]] || { echo "Docker returned an invalid OSRM image ID." >&2; exit 2; }
OSRM_IMAGE_DIGEST="$(docker image inspect "$OSRM_IMAGE" --format '{{range .RepoDigests}}{{println .}}{{end}}' | grep -F "$OSRM_IMAGE@" | head -n 1 || true)"
OSRM_VERSION_LABEL="$(docker image inspect "$OSRM_IMAGE" --format '{{index .Config.Labels "org.opencontainers.image.version"}}' 2>/dev/null || true)"
[[ "$OSRM_VERSION_LABEL" == "<no value>" ]] && OSRM_VERSION_LABEL=""

# Avoid rebuilding unchanged extracts with the same OSRM image after a validated build.
for manifest in "$VERSION_ROOT"/*/manifest.json; do
  [[ -f "$manifest" ]] || continue
  if grep -Fq "\"pbfSha256\": \"$PBF_SHA256\"" "$manifest" &&
     grep -Fq "\"osrmImage\": \"$OSRM_IMAGE\"" "$manifest" &&\n     grep -Fq "\"osrmImageId\": \"$OSRM_IMAGE_ID\"" "$manifest" &&
     jq -e '.coverageStatus == "validated" and .coverageTest.status == "passed" and .coverageTest.testCount >= 3 and ((.coverageTest.requiredTypes // []) | (index("urban") != null and index("rural") != null and index("inter-settlement") != null))' "$manifest" >/dev/null; then
    rm -f "$PBF_FILE" "$PBF_FILE.md5"
    EXISTING_VERSION="$(basename "$(dirname "$manifest")")"
    EXISTING_GRAPH_VERSION="$(jq -er '.graphVersion' "$manifest")"
    if [[ -n "${OSRM_BUILD_RESULT_FILE:-}" ]]; then
      RESULT_TEMP="${OSRM_BUILD_RESULT_FILE}.tmp"
      jq -n --arg status "unchanged" --arg version "$EXISTING_VERSION" --arg graphVersion "$EXISTING_GRAPH_VERSION" \
        '{status:$status,version:$version,graphVersion:$graphVersion}' > "$RESULT_TEMP"
      mv -f "$RESULT_TEMP" "$OSRM_BUILD_RESULT_FILE"
    fi
    rm -f "$PBF_FILE" "$PBF_FILE.md5" "$BUILD_DIR/coverage-test.json" "$BUILD_DIR/baseline-comparison.json" "$BUILD_DIR/osm-connectivity-report.json" "$BUILD_DIR/osm-audit-quality.json"
    rmdir "$BUILD_DIR"
    BUILD_OK=true
    echo "No OSM data or OSRM image change detected; reusing validated graph $EXISTING_GRAPH_VERSION."
    exit 0
  fi
done
OSM_LAST_MODIFIED="$(curl -fsSIL "$BASE_URL/$OSM_DATASET_NAME-latest.osm.pbf" 2>/dev/null | awk 'BEGIN{IGNORECASE=1} /^Last-Modified:/ {sub(/\r$/,""); sub(/^[^:]*:[[:space:]]*/,""); value=$0} END{print value}')"
OSM_DATA_TIMESTAMP="$(date -u -d "$OSM_LAST_MODIFIED" +%Y-%m-%dT%H:%M:%SZ 2>/dev/null || true)"
GRAPH_BUILT_AT="$(date -u +%Y-%m-%dT%H:%M:%SZ)"

echo "Building versioned MLD graph: $GRAPH_NAME"
docker run --rm -t --cpus="$OSRM_BUILD_CPUS" --memory="$OSRM_BUILD_MEMORY_BYTES" -v "$BUILD_DIR:/data" "$OSRM_IMAGE_ID" osrm-extract --threads "$OSRM_BUILD_THREADS" -p /opt/car.lua "/data/$OSM_DATASET_NAME-latest.osm.pbf"
docker run --rm -t --cpus="$OSRM_BUILD_CPUS" --memory="$OSRM_BUILD_MEMORY_BYTES" -v "$BUILD_DIR:/data" "$OSRM_IMAGE_ID" osrm-partition --threads "$OSRM_BUILD_THREADS" "/data/$RAW_GRAPH_NAME.osrm"
docker run --rm -t --cpus="$OSRM_BUILD_CPUS" --memory="$OSRM_BUILD_MEMORY_BYTES" -v "$BUILD_DIR:/data" "$OSRM_IMAGE_ID" osrm-customize --threads "$OSRM_BUILD_THREADS" "/data/$RAW_GRAPH_NAME.osrm"

# Keep OSRM's expected basename stable within this immutable version directory.
for file in "$BUILD_DIR"/"$RAW_GRAPH_NAME.osrm"*; do
  [[ -e "$file" ]] || continue
  suffix="${file#"$BUILD_DIR/$RAW_GRAPH_NAME.osrm"}"
  mv "$file" "$BUILD_DIR/$GRAPH_NAME.osrm$suffix"
done

# Create a deterministic integrity inventory for every generated OSRM component.
GRAPH_FILES_TMP="$BUILD_DIR/graph-files.json"
find "$BUILD_DIR" -maxdepth 1 -type f -name "$GRAPH_NAME.osrm*" -print0 |
  LC_ALL=C sort -z |
  while IFS= read -r -d '' file; do
    name="$(basename "$file")"
    size="$(stat -c '%s' "$file")"
    sha="$(sha256sum "$file" | awk '{print $1}')"
    jq -n --arg name "$name" --argjson size "$size" --arg sha "$sha" '{name:$name,sizeBytes:$size,sha256:$sha}'
  done | jq -s '.' > "$GRAPH_FILES_TMP"
for suffix in "" ".partition" ".cells" ".cell_metrics" ".properties"; do
  [[ -s "$BUILD_DIR/$GRAPH_NAME.osrm$suffix" ]] || { echo "OSRM MLD build is missing required component: $GRAPH_NAME.osrm$suffix" >&2; exit 2; }
done
[[ "$(jq 'length' "$GRAPH_FILES_TMP")" -ge 5 ]] || { echo "OSRM build produced too few graph component files." >&2; exit 2; }


SMOKE_STATUS="not-run"
COVERAGE_STATUS="unverified"
if [[ -n "${OSRM_TEST_COORDINATES:-}" ]]; then
  echo "Starting temporary local OSRM instance for route smoke test…"
  CONTAINER_ID="$(docker run -d --rm --cpus="$OSRM_RUNTIME_CPUS" --memory="$OSRM_RUNTIME_MEMORY_BYTES" -p 127.0.0.1::5000 -v "$BUILD_DIR:/data:ro" "$OSRM_IMAGE_ID" osrm-routed --threads "$OSRM_RUNTIME_THREADS" --algorithm mld "/data/$GRAPH_NAME.osrm")"
  stop_router() { docker stop "$CONTAINER_ID" >/dev/null 2>&1 || true; }
  trap 'stop_router; cleanup' EXIT
  HOST_PORT=""
  for _ in $(seq 1 30); do
    HOST_PORT="$(docker port "$CONTAINER_ID" 5000/tcp 2>/dev/null | awk -F: 'NR==1 {print $NF}')"
    [[ -n "$HOST_PORT" ]] && break
    sleep 1
  done
  if [[ -z "$HOST_PORT" ]]; then echo "Could not obtain temporary OSRM port." >&2; exit 1; fi
  ORIGIN_COORDINATE="${OSRM_TEST_COORDINATES%%;*}"
  READY=false
  for _ in $(seq 1 30); do
    if curl -fsS --max-time 2 "http://127.0.0.1:$HOST_PORT/nearest/v1/driving/$ORIGIN_COORDINATE?number=1" | grep -q '"code":"Ok"'; then READY=true; break; fi
    sleep 1
  done
  if [[ "$READY" != true ]]; then echo "Temporary OSRM graph did not become ready for nearest-point checks." >&2; exit 1; fi
  OSRM_BASE_URL="http://127.0.0.1:$HOST_PORT" OSRM_TEST_COORDINATES="$OSRM_TEST_COORDINATES" "$ROOT/test-route.sh"
  SMOKE_STATUS="passed"
  COVERAGE_STATUS="smoke-tested"
  if [[ -n "${OSRM_COVERAGE_TESTS_FILE:-}" ]]; then
    [[ -f "$OSRM_COVERAGE_TESTS_FILE" && ! -L "$OSRM_COVERAGE_TESTS_FILE" ]] || { echo "Coverage suite file must exist and must not be a symlink." >&2; exit 2; }
    node "$ROOT/validate-coverage-suite.mjs" "http://127.0.0.1:$HOST_PORT" "$OSRM_COVERAGE_TESTS_FILE" > "$BUILD_DIR/coverage-test.json"
    COVERAGE_STATUS="validated"
    if [[ -n "${OSRM_BASELINE_COVERAGE_MANIFEST:-}" ]]; then
      [[ -f "$OSRM_BASELINE_COVERAGE_MANIFEST" && ! -L "$OSRM_BASELINE_COVERAGE_MANIFEST" ]] || { echo "Baseline coverage manifest must exist and must not be a symlink." >&2; exit 2; }
      node "$ROOT/compare-coverage-reports.mjs" "$OSRM_BASELINE_COVERAGE_MANIFEST" "$BUILD_DIR/coverage-test.json" > "$BUILD_DIR/baseline-comparison.json"
    else
      echo "WARNING: no OSRM_BASELINE_COVERAGE_MANIFEST supplied; cross-version regression comparison was skipped."
    fi
  else
    echo "WARNING: only the basic smoke route passed. Set OSRM_COVERAGE_TESTS_FILE with at least 3 representative routes before candidate deployment."
  fi
  stop_router
  trap cleanup EXIT
else
  echo "No OSRM_TEST_COORDINATES supplied; graph will remain unverified until a route smoke test is run."
fi

if [[ "$KEEP_PBF" != true ]]; then rm -f "$PBF_FILE" "$PBF_FILE.md5"; fi
jq -n \
  --arg dataset "$OSM_DATASET_NAME" --arg dataRegionPath "$OSM_REGION_PATH" \
  --arg osmDataTimestamp "$OSM_DATA_TIMESTAMP" --arg graphVersion "$GRAPH_NAME" \
  --arg graphBuiltAt "$GRAPH_BUILT_AT" --arg pbfSha256 "$PBF_SHA256" \
  --arg osrmImage "$OSRM_IMAGE" --arg osrmImageId "$OSRM_IMAGE_ID" \\
  --arg osrmImageDigest "$OSRM_IMAGE_DIGEST" --arg osrmVersion "$OSRM_VERSION_LABEL" \\
  --arg coverageStatus "$COVERAGE_STATUS" \
  --arg smokeTestStatus "$SMOKE_STATUS" \
  --argjson buildThreads "$OSRM_BUILD_THREADS" \
  --argjson buildCpus "$OSRM_BUILD_CPUS" \
  --argjson buildMemory "$OSRM_BUILD_MEMORY_BYTES" \
  --slurpfile coverageTest "$BUILD_DIR/coverage-test.json" \
  --slurpfile osmConnectivity "$BUILD_DIR/osm-connectivity-report.json" \
  --slurpfile osmAuditQuality "$BUILD_DIR/osm-audit-quality.json" \
  --slurpfile baselineComparison "$BUILD_DIR/baseline-comparison.json" \
  --slurpfile graphFiles "$BUILD_DIR/graph-files.json" \
  '{
    dataset:$dataset, dataSource:"geofabrik", dataRegionPath:$dataRegionPath,
    osmDataTimestamp:$osmDataTimestamp, graphVersion:$graphVersion,
    graphBuiltAt:$graphBuiltAt, pbfSha256:$pbfSha256, osrmImage:$osrmImage,
    osrmImageId:$osrmImageId, osrmImageDigest:$osrmImageDigest, osrmVersion:$osrmVersion,
    graphIntegrityStatus:"verified", graphFiles:$graphFiles[0],
    buildResources:{threads:$buildThreads,cpus:$buildCpus,memoryBytes:$buildMemory},
    coverageStatus:$coverageStatus, smokeTestStatus:$smokeTestStatus,
    coverageTest:(if ($coverageTest|length)>0 and $coverageTest[0] != null then $coverageTest[0] else null end),
    osmConnectivity:(if ($osmConnectivity|length)>0 and $osmConnectivity[0] != null then $osmConnectivity[0] else null end),
    osmAuditQuality:(if ($osmAuditQuality|length)>0 and $osmAuditQuality[0] != null then $osmAuditQuality[0] else null end),
    baselineComparison:(if ($baselineComparison|length)>0 and $baselineComparison[0] != null then $baselineComparison[0] else null end)
  }' > "$BUILD_DIR/manifest.json"
rm -f "$BUILD_DIR/coverage-test.json" "$BUILD_DIR/baseline-comparison.json" "$BUILD_DIR/osm-connectivity-report.json" "$BUILD_DIR/osm-audit-quality.json" "$BUILD_DIR/graph-files.json"
BUILD_OK=true
if [[ -n "${OSRM_BUILD_RESULT_FILE:-}" ]]; then
  RESULT_TEMP="${OSRM_BUILD_RESULT_FILE}.tmp"
  jq -n --arg status "built" --arg version "$VERSION" --arg graphVersion "$GRAPH_NAME" \
    '{status:$status,version:$version,graphVersion:$graphVersion}' > "$RESULT_TEMP"
  mv -f "$RESULT_TEMP" "$OSRM_BUILD_RESULT_FILE"
fi
echo
echo "Immutable graph build complete: $GRAPH_PATH"
echo "Manifest: $BUILD_DIR/manifest.json"
echo "Next: deploy this graph as a new backend, test it through the gateway, then update the registry."
echo "The currently serving graph was not changed."
