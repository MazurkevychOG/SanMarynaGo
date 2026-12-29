#!/usr/bin/env bash
set -euo pipefail
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
TMP="$(mktemp -d)"; trap 'rm -rf "$TMP"' EXIT
GRAPH="$TMP/graph"; mkdir -p "$GRAPH"
for suffix in "" ".partition" ".cells" ".cell_metrics" ".properties" ".names"; do printf 'fixture-%s\n' "$suffix" > "$GRAPH/sample-v1.osrm$suffix"; done
make_manifest() {
 local dir="$1"; local entries=()
 while IFS= read -r -d '' file; do
  local name size hash
  name="$(basename "$file")"; size="$(stat -c '%s' "$file")"; hash="$(sha256sum "$file" | awk '{print $1}')"
  entries+=( "$(jq -n --arg name "$name" --argjson size "$size" --arg sha "$hash" '{name:$name,sizeBytes:$size,sha256:$sha}')" )
 done < <(find "$dir" -maxdepth 1 -type f -name 'sample-v1.osrm*' -print0)
 printf '%s\n' "${entries[@]}" | jq -s '{graphVersion:"sample-v1",graphIntegrityStatus:"verified",graphFiles:.}' > "$TMP/manifest.json"
}
make_manifest "$GRAPH"
bash "$ROOT/verify-built-graph.sh" "$TMP/manifest.json" "$GRAPH" >/dev/null
echo "PASS: valid graph inventory"
printf 'tampered\n' >> "$GRAPH/sample-v1.osrm"
if bash "$ROOT/verify-built-graph.sh" "$TMP/manifest.json" "$GRAPH" >/dev/null 2>&1; then echo "FAIL: checksum mismatch accepted" >&2; exit 1; fi
echo "PASS: modified graph file rejected"
make_manifest "$GRAPH"; rm "$GRAPH/sample-v1.osrm.cells"
if bash "$ROOT/verify-built-graph.sh" "$TMP/manifest.json" "$GRAPH" >/dev/null 2>&1; then echo "FAIL: missing graph file accepted" >&2; exit 1; fi
echo "PASS: missing graph file rejected"
make_manifest "$GRAPH"; printf 'unexpected\n' > "$GRAPH/sample-v1.osrm.extra"
if bash "$ROOT/verify-built-graph.sh" "$TMP/manifest.json" "$GRAPH" >/dev/null 2>&1; then echo "FAIL: unmanifested graph file accepted" >&2; exit 1; fi
echo "PASS: unmanifested graph file rejected"
echo "All OSRM graph integrity tests passed."
