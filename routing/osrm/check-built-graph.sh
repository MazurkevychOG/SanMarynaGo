#!/usr/bin/env bash
set -euo pipefail

if [[ $# -ne 1 ]]; then
  echo "Usage: check-built-graph.sh MANIFEST_PATH" >&2
  exit 2
fi

MANIFEST="$1"
if [[ ! -e "$MANIFEST" ]]; then
  echo "No new graph manifest found; the source data and OSRM image are unchanged. Candidate deployment is skipped."
  exit 10
fi
if [[ -L "$MANIFEST" || ! -f "$MANIFEST" ]]; then
  echo "Graph manifest must be a regular, non-symlink file: $MANIFEST" >&2
  exit 2
fi
jq -e '.coverageStatus == "validated" and (.graphVersion | type == "string" and length > 0) and .coverageTest.status == "passed" and (.coverageTest.testCount | type == "number" and . >= 3)' "$MANIFEST" >/dev/null || {
  echo "Graph manifest is not valid or lacks a passing 3+ route coverage suite: $MANIFEST" >&2
  exit 2
}
echo "Validated graph manifest found: $MANIFEST"
