#!/usr/bin/env bash
set -euo pipefail
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT
mkdir -p "$TMP/bin" "$TMP/data/versions/sample" "$TMP/gateway/config"
cat > "$TMP/bin/docker" <<'MOCK'
#!/usr/bin/env bash
if [[ "$1" == "ps" && "$2" == "-aq" ]]; then echo mounted-container; exit 0; fi
if [[ "$1" == "inspect" ]]; then echo "$OSRM_MOUNTED_GRAPH_DIR"; exit 0; fi
exit 1
MOCK
chmod +x "$TMP/bin/docker"
for version in registry-mounted candidate-mounted; do
  mkdir -p "$TMP/data/versions/sample/$version"
  printf '{"graphVersion":"sample-%s"}\n' "$version" > "$TMP/data/versions/sample/$version/manifest.json"
  printf "test-graph\n" > "$TMP/data/versions/sample/$version/sample-$version.osrm"
  sleep 1
done
printf '{"regions":[{"graphVersion":"sample-registry-mounted"}]}\n' > "$TMP/gateway/config/regions.json"
printf '{"graphVersion":"sample-candidate-mounted"}\n' > "$TMP/gateway/candidate-sample.json"
export OSRM_MOUNTED_GRAPH_DIR="$TMP/data/versions/sample/registry-mounted"
for version in v1 v2 v3; do
  mkdir -p "$TMP/data/versions/sample/$version"
  printf '{"graphVersion":"sample-%s"}\n' "$version" > "$TMP/data/versions/sample/$version/manifest.json"
  printf "test-graph\n" > "$TMP/data/versions/sample/$version/sample-$version.osrm"
  sleep 1
done
mkdir -p "$TMP/data/versions/sample/incomplete-newest"
# Unsafe manifest paths and symlinked manifests/graphs must never become deletion candidates.
mkdir -p "$TMP/data/versions/sample/unsafe-path" "$TMP/data/versions/sample/symlink-manifest" "$TMP/data/versions/sample/symlink-graph"
printf '{"graphVersion":"../../outside"}\\n' > "$TMP/data/versions/sample/unsafe-path/manifest.json"
printf '{"graphVersion":"sample-symlink-manifest"}\\n' > "$TMP/data/versions/sample/symlink-manifest/external.json"
ln -s external.json "$TMP/data/versions/sample/symlink-manifest/manifest.json"
printf '{"graphVersion":"sample-symlink-graph"}\\n' > "$TMP/data/versions/sample/symlink-graph/manifest.json"
printf "external-data\\n" > "$TMP/external.osrm"
ln -s "$TMP/external.osrm" "$TMP/data/versions/sample/symlink-graph/sample-symlink-graph.osrm"
export PATH="$TMP/bin:$PATH" OSRM_DATA_DIR="$TMP/data" OSRM_GATEWAY_DIR="$TMP/gateway"
DRY_RUN="$(bash "$SCRIPT_DIR/manage-region-versions.sh" sample --keep 2)"
printf "%s\n" "$DRY_RUN"
grep -q 'WOULD REMOVE v1' <<< "$DRY_RUN"
grep -q 'KEEP registry-mounted (mounted by Docker container mounted-container)' <<< "$DRY_RUN"
grep -q 'KEEP candidate-mounted' <<< "$DRY_RUN"
grep -q 'KEEP unsafe-path (unsafe graphVersion in manifest)' <<< "$DRY_RUN"
grep -q 'KEEP symlink-manifest (no safe, valid completed manifest)' <<< "$DRY_RUN"
grep -q 'KEEP symlink-graph (graph file is missing or a symlink; retain for diagnosis)' <<< "$DRY_RUN"
[[ -d "$TMP/data/versions/sample/v1" ]]
SPACE_PLAN="$(bash "$SCRIPT_DIR/manage-region-versions.sh" sample --keep 2 --min-free-gib 999999)"
grep -q "Free-space target: 999999 GiB" <<< "$SPACE_PLAN"
grep -q "WOULD REMOVE v1" <<< "$SPACE_PLAN"
[[ -d "$TMP/data/versions/sample/v1" ]]
bash "$SCRIPT_DIR/manage-region-versions.sh" sample --keep 2 --apply >/dev/null
[[ ! -d "$TMP/data/versions/sample/v1" ]]
[[ -d "$TMP/data/versions/sample/v2" && -d "$TMP/data/versions/sample/v3" ]]
[[ -d "$TMP/data/versions/sample/incomplete-newest" ]]
[[ -d "$TMP/data/versions/sample/registry-mounted" && -d "$TMP/data/versions/sample/candidate-mounted" ]]
[[ -e "$TMP/external.osrm" && -L "$TMP/data/versions/sample/symlink-graph/sample-symlink-graph.osrm" ]]
echo "OSRM version-retention tests passed."
