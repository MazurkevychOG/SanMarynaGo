#!/usr/bin/env bash
set -euo pipefail
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT
mkdir -p "$TMP/data/versions/sample/graph-v1"
NOW="$(date -u +%Y-%m-%dT%H:%M:%SZ)"
cat > "$TMP/data/versions/sample/graph-v1/manifest.json" <<EOF
{"graphVersion":"sample-graph-v1","osmDataTimestamp":"$NOW","coverageStatus":"validated"}
EOF
cat > "$TMP/registry.json" <<EOF
{"regions":[{"id":"sample-region","enabled":true,"dataRegionPath":"europe/sample","graphVersion":"sample-graph-v1","osmDataTimestamp":"$NOW"}],"crossRegion":null}
EOF
export ROUTING_REGISTRY_PATH="$TMP/registry.json" OSRM_DATA_DIR="$TMP/data"
bash "$ROOT/check-region-freshness.sh" --max-age-days 45 | grep -q 'fresh'
bash "$ROOT/check-region-freshness.sh" --json | jq -e '.backends[0].status == "fresh"' >/dev/null
OLD="$(date -u -d '90 days ago' +%Y-%m-%dT%H:%M:%SZ)"
sed "s/$NOW/$OLD/g" "$TMP/registry.json" > "$TMP/stale.json"
export ROUTING_REGISTRY_PATH="$TMP/stale.json"
if bash "$ROOT/check-region-freshness.sh" --max-age-days 45 >/dev/null; then
  echo "Expected stale active graph to return exit 1." >&2; exit 1
else
  status=$?; [[ "$status" -eq 1 ]]
fi
grep -q 'stale' <(bash "$ROOT/check-region-freshness.sh" --max-age-days 45 2>&1 || true)
cat > "$TMP/missing.json" <<EOF
{"regions":[{"id":"missing-region","enabled":true,"dataRegionPath":"europe/missing","graphVersion":"missing-graph","osmDataTimestamp":"$NOW"}],"crossRegion":null}
EOF
export ROUTING_REGISTRY_PATH="$TMP/missing.json"
if bash "$ROOT/check-region-freshness.sh" >/dev/null 2>&1; then
  echo "Expected missing manifest to return exit 2." >&2; exit 1
else
  status=$?; [[ "$status" -eq 2 ]]
fi
echo "OSRM graph freshness tests passed."
