#!/usr/bin/env bash
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
GATE="$ROOT/require-osm-audit-quality.sh"
TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT

pass() {
  local name="$1" quality="$2"
  printf '%s\n' "$quality" | jq '{osmAuditQuality:.}' > "$TMP/$name.json"
  bash "$GATE" "$TMP/$name.json" >/dev/null
  echo "PASS: $name is accepted"
}

reject() {
  local name="$1" document="$2"
  printf '%s\n' "$document" > "$TMP/$name.json"
  if bash "$GATE" "$TMP/$name.json" >/dev/null 2>&1; then
    echo "FAIL: $name should have been rejected" >&2
    exit 1
  fi
  echo "PASS: $name is rejected"
}

pass passed '{"schemaVersion":1,"status":"passed","blockingIssues":[],"advisories":[]}'
pass review '{"schemaVersion":1,"status":"review","blockingIssues":[],"advisories":[{"code":"topology_review"}]}'

reject blocked '{"osmAuditQuality":{"schemaVersion":1,"status":"blocked","blockingIssues":["invalid report"],"advisories":[]}}'
reject missing-quality '{"coverageStatus":"validated"}'
reject wrong-schema '{"osmAuditQuality":{"schemaVersion":2,"status":"passed","blockingIssues":[],"advisories":[]}}'
reject nonempty-blockers '{"osmAuditQuality":{"schemaVersion":1,"status":"passed","blockingIssues":["error"],"advisories":[]}}'
reject blockers-not-array '{"osmAuditQuality":{"schemaVersion":1,"status":"passed","blockingIssues":{},"advisories":[]}}'
reject advisories-not-array '{"osmAuditQuality":{"schemaVersion":1,"status":"passed","blockingIssues":[],"advisories":{}}}'
reject unknown-status '{"osmAuditQuality":{"schemaVersion":1,"status":"unknown","blockingIssues":[],"advisories":[]}}'

echo "All OSM audit deployment-gate tests passed."
