#!/usr/bin/env bash
set -euo pipefail
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT

if bash "$ROOT/check-built-graph.sh" "$TMP/missing/manifest.json" >/dev/null 2>&1; then
  echo "Expected unchanged build to return the skip status." >&2; exit 1
else
  status=$?; [[ "$status" -eq 10 ]]
fi

cat > "$TMP/valid.json" <<'EOF'
{"graphVersion":"sample-v2","coverageStatus":"validated"}
EOF
bash "$ROOT/check-built-graph.sh" "$TMP/valid.json" >/dev/null

cat > "$TMP/unvalidated.json" <<'EOF'
{"graphVersion":"sample-v3","coverageStatus":"unverified"}
EOF
if bash "$ROOT/check-built-graph.sh" "$TMP/unvalidated.json" >/dev/null 2>&1; then
  echo "Expected unvalidated graph manifest to be rejected." >&2; exit 1
else
  status=$?; [[ "$status" -eq 2 ]]
fi

echo "OSRM candidate build-result tests passed."
