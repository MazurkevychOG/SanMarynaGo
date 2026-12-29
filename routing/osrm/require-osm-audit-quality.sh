#!/usr/bin/env bash
set -euo pipefail

# Fail closed unless the graph manifest contains a structurally valid,
# non-blocked OSM audit quality result. "review" is allowed: topology
# anomalies are advisory and must be reviewed separately.
if [[ $# -ne 1 || ! -f "$1" ]]; then
  echo "Usage: require-osm-audit-quality.sh MANIFEST.json" >&2
  exit 2
fi

MANIFEST="$1"
if ! jq -e '
  .osmAuditQuality as $quality |
  ($quality | type == "object") and
  ($quality.schemaVersion == 1) and
  (($quality.status == "passed") or ($quality.status == "review")) and
  (($quality.blockingIssues | type == "array") and ($quality.blockingIssues | length == 0)) and
  ($quality.advisories | type == "array")
' "$MANIFEST" >/dev/null 2>&1; then
  echo "Candidate manifest has no valid, non-blocked OSM audit quality result; rebuild or inspect the graph." >&2
  exit 2
fi

echo "OSM audit quality gate passed."
