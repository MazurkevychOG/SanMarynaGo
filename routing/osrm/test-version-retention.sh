#!/usr/bin/env bash
set -euo pipefail
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT
mkdir -p "$TMP/bin" "$TMP/data/versions/sample"
cat > "$TMP/bin/docker" <<'MOCK'
#!/usr/bin/env bash
if [[ "$1" == "ps" && "$2" == "-aq" ]]; then exit 0; fi
exit 1
MOCK
chmod +x "$TMP/bin/docker"
for version in v1 v2 v3; do
  mkdir -p "$TMP/data/versions/sample/$version"
  printf '{"graphVersion":"sample-%s"}\n' "$version" > "$TMP/data/versions/sample/$version/manifest.json"
  printf "test-graph\\n" > "$TMP/data/versions/sample/$version/sample-$version.osrm"
  sleep 1
done
mkdir -p "$TMP/data/versions/sample/incomplete-newest"
export PATH="$TMP/bin:$PATH" OSRM_DATA_DIR="$TMP/data"
DRY_RUN="$(bash "$SCRIPT_DIR/manage-region-versions.sh" sample --keep 2)"
printf '%s\\n' "$DRY_RUN"
grep -q 'WOULD REMOVE v1' <<< "$DRY_RUN"
[[ -d "$TMP/data/versions/sample/v1" ]]
SPACE_PLAN="$(bash "$SCRIPT_DIR/manage-region-versions.sh" sample --keep 2 --min-free-gib 999999)"
grep -q "Free-space target: 999999 GiB" <<< "$SPACE_PLAN"
grep -q "WOULD REMOVE v1" <<< "$SPACE_PLAN"
[[ -d "$TMP/data/versions/sample/v1" ]]
bash "$SCRIPT_DIR/manage-region-versions.sh" sample --keep 2 --apply >/dev/null
[[ ! -d "$TMP/data/versions/sample/v1" ]]
[[ -d "$TMP/data/versions/sample/v2" && -d "$TMP/data/versions/sample/v3" ]]
[[ -d "$TMP/data/versions/sample/incomplete-newest" ]]
echo "OSRM version-retention tests passed."
