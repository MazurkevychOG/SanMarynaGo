#!/usr/bin/env bash
set -euo pipefail
if [[ $# -ne 2 ]]; then echo "Usage: verify-built-graph.sh MANIFEST_PATH GRAPH_DIRECTORY" >&2; exit 2; fi
MANIFEST="$1"; GRAPH_DIR="$2"
[[ -f "$MANIFEST" && ! -L "$MANIFEST" ]] || { echo "Graph manifest must be a regular non-symlink file." >&2; exit 2; }
[[ -d "$GRAPH_DIR" && ! -L "$GRAPH_DIR" ]] || { echo "Graph directory must be a regular directory, not a symlink." >&2; exit 2; }
GRAPH_VERSION="$(jq -er '.graphVersion | select(type == "string" and test("^[A-Za-z0-9._-]+$"))' "$MANIFEST")"
jq -e '
 .graphIntegrityStatus == "verified" and
 (.graphFiles | type == "array" and length >= 5) and
 ([.graphFiles[].name] | length == (unique | length)) and
 all(.graphFiles[]; (.name | type == "string") and (.sizeBytes | type == "number" and . > 0 and floor == .) and (.sha256 | type == "string" and test("^[a-f0-9]{64}$")))
' "$MANIFEST" >/dev/null || { echo "Manifest lacks a valid graph integrity inventory." >&2; exit 2; }
for suffix in "" ".partition" ".cells" ".cell_metrics" ".properties"; do
 [[ -s "$GRAPH_DIR/$GRAPH_VERSION.osrm$suffix" ]] || { echo "Required MLD graph component is missing or empty: $GRAPH_VERSION.osrm$suffix" >&2; exit 2; }
done
EXPECTED="$(mktemp)"; ACTUAL="$(mktemp)"
trap 'rm -f "$EXPECTED" "$ACTUAL"' EXIT
jq -r '.graphFiles[].name' "$MANIFEST" | LC_ALL=C sort > "$EXPECTED"
while IFS= read -r -d '' file; do
 name="$(basename "$file")"
 [[ -f "$file" && ! -L "$file" ]] || { echo "Graph component is not a regular file: $name" >&2; exit 2; }
 printf '%s\n' "$name"
done < <(find "$GRAPH_DIR" -maxdepth 1 -type f -name "$GRAPH_VERSION.osrm*" -print0) | LC_ALL=C sort > "$ACTUAL"
if ! cmp -s "$EXPECTED" "$ACTUAL"; then
 echo "Graph directory file set does not match the manifest inventory." >&2
 diff -u "$EXPECTED" "$ACTUAL" >&2 || true
 exit 2
fi
while IFS=$'\t' read -r name expected_size expected_hash; do
 file="$GRAPH_DIR/$name"
 [[ -f "$file" && ! -L "$file" ]] || { echo "Manifest component is missing or unsafe: $name" >&2; exit 2; }
 actual_size="$(stat -c '%s' "$file")"
 actual_hash="$(sha256sum "$file" | awk '{print $1}')"
 [[ "$actual_size" == "$expected_size" ]] || { echo "Graph component size mismatch: $name" >&2; exit 2; }
 [[ "$actual_hash" == "$expected_hash" ]] || { echo "Graph component SHA-256 mismatch: $name" >&2; exit 2; }
done < <(jq -r '.graphFiles[] | [.name, (.sizeBytes|tostring), .sha256] | @tsv' "$MANIFEST")
echo "OSRM graph integrity verified."
