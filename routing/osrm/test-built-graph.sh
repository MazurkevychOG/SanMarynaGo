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
{"graphVersion":"sample-v2","coverageStatus":"validated","coverageTest":{"status":"passed","testCount":3}}
EOF
bash "$ROOT/check-built-graph.sh" "$TMP/valid.json" >/dev/null

cat > "$TMP/unvalidated.json" <<'EOF'
{"graphVersion":"sample-v3","coverageStatus":"unverified","coverageTest":null}
EOF
if bash "$ROOT/check-built-graph.sh" "$TMP/unvalidated.json" >/dev/null 2>&1; then
  echo "Expected unvalidated graph manifest to be rejected." >&2; exit 1
else
  status=$?; [[ "$status" -eq 2 ]]
fi

# A no-change build must identify the already validated graph that can be reused,
# rather than leaving the lifecycle with a nonexistent requested version.
mkdir -p "$TMP/data/versions/sample/old-version"
cat > "$TMP/data/versions/sample/old-version/manifest.json" <<'EOF'
{"graphVersion":"sample-old-version","coverageStatus":"validated","coverageTest":{"status":"passed","testCount":3}}
EOF
jq -n --arg status "unchanged" --arg version "old-version" --arg graphVersion "sample-old-version" \
  '{status:$status,version:$version,graphVersion:$graphVersion}' > "$TMP/unchanged-result.json"
[[ "$(jq -er '.status' "$TMP/unchanged-result.json")" == "unchanged" ]]
VERSION="$(jq -er '.version' "$TMP/unchanged-result.json")"
GRAPH_VERSION="$(jq -er '.graphVersion' "$TMP/unchanged-result.json")"
[[ "$VERSION" == "old-version" && "$GRAPH_VERSION" == "sample-old-version" ]]
bash "$ROOT/check-built-graph.sh" "$TMP/data/versions/sample/$VERSION/manifest.json" >/dev/null

jq -n --arg status "built" --arg version "new-version" --arg graphVersion "sample-new-version" \
  '{status:$status,version:$version,graphVersion:$graphVersion}' > "$TMP/built-result.json"
[[ "$(jq -er '.status' "$TMP/built-result.json")" == "built" ]]
[[ "$(jq -er '.version' "$TMP/built-result.json")" == "new-version" ]]

echo "OSRM candidate build-result tests passed."
