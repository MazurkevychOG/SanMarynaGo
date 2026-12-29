#!/usr/bin/env bash
set -euo pipefail
if [[ $# -ne 2 ]]; then echo "Usage: verify-restored-osrm-runtime.sh MANIFEST_PATH GRAPH_DIRECTORY" >&2; exit 2; fi
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../osrm" && pwd)"
MANIFEST="$1"; GRAPH_DIR="$2"
die() { echo "ERROR: $*" >&2; exit 2; }
for command in docker curl jq node; do command -v "$command" >/dev/null 2>&1 || die "Missing required command: $command"; done
[[ -f "$MANIFEST" && ! -L "$MANIFEST" && -d "$GRAPH_DIR" && ! -L "$GRAPH_DIR" ]] || die "Manifest and graph directory must exist and must not be symlinks."
GRAPH="$(jq -er '.graphVersion | select(type == "string" and test("^[A-Za-z0-9._-]+$"))' "$MANIFEST")"
IMAGE_ID="$(bash "$ROOT/verify-osrm-image.sh" "$MANIFEST")"
SUITE="$(mktemp)"
CONTAINER="sanmarynago-restore-check-$$"
cleanup() { docker rm -f "$CONTAINER" >/dev/null 2>&1 || true; rm -f "$SUITE"; }
trap cleanup EXIT
jq -e '.coverageTest.status == "passed" and (.coverageTest.results | type == "array" and length >= 3) and (.coverageTest.requiredTypes | type == "array")' "$MANIFEST" >/dev/null || die "Restored manifest has no complete passing representative route suite."
jq '{requiredTypes:.coverageTest.requiredTypes,routes:[.coverageTest.results[] | {id,type,origin,destination}]}' "$MANIFEST" > "$SUITE"
node "$ROOT/validate-coverage-suite.mjs" --validate-only "$SUITE" >/dev/null || die "Stored representative route suite is invalid."
docker run -d --name "$CONTAINER" --publish "127.0.0.1::5000" --volume "$GRAPH_DIR:/data:ro" "$IMAGE_ID" osrm-routed --algorithm mld "/data/$GRAPH.osrm" >/dev/null
mapping="$(docker port "$CONTAINER" 5000/tcp | head -n 1)"
[[ "$mapping" =~ ^127\.0\.0\.1:([0-9]+)$ ]] || die "Docker did not publish the temporary router on loopback only."
BASE_URL="http://$mapping"
ORIGIN="$(jq -r '.routes[0].origin' "$SUITE")"
READY=false
for _ in $(seq 1 45); do
  if curl -fsS --connect-timeout 2 --max-time 3 "$BASE_URL/nearest/v1/driving/$ORIGIN?number=1" | jq -e '.code == "Ok" and (.waypoints | length > 0)' >/dev/null; then READY=true; break; fi
  sleep 2
done
[[ "$READY" == true ]] || die "Restored OSRM container did not pass its nearest-point readiness probe."
echo "Restored OSRM container is ready; running stored representative routes."
node "$ROOT/validate-coverage-suite.mjs" "$BASE_URL" "$SUITE" >/dev/null || die "Restored OSRM runtime failed representative route tests."
echo "RUNTIME-OK graph=$GRAPH (temporary container, nearest probe and representative routes passed)"
