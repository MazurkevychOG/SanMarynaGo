#!/usr/bin/env bash
set -euo pipefail
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT

mkdir -p "$TMP/bin" "$TMP/app/routing/gateway/config" \
  "$TMP/app/routing/osrm/data/versions/sample/20261228T000000Z" \
  "$TMP/fixture$TMP/app/routing/gateway/config" \
  "$TMP/fixture$TMP/app/routing/osrm/data/versions/sample/20261228T000000Z"
cp "$SCRIPT_DIR/../gateway/validate-registry.mjs" "$TMP/app/routing/gateway/validate-registry.mjs"
printf 'test-password\n' > "$TMP/password"
printf '{"regions":[{"id":"sample","enabled":true,"baseUrl":"https://router.example.net","bounds":[0,0,5,5],"graphVersion":"sample-graph"}],"crossRegion":null}\n' > "$TMP/app/routing/gateway/config/regions.json"
printf 'graphdata\n' > "$TMP/app/routing/osrm/data/versions/sample/20261228T000000Z/sample-graph.osrm"
printf '{"graphVersion":"sample-graph","coverageStatus":"validated"}\n' > "$TMP/app/routing/osrm/data/versions/sample/20261228T000000Z/manifest.json"
cp "$TMP/app/routing/gateway/config/regions.json" "$TMP/fixture$TMP/app/routing/gateway/config/regions.json"
cp "$TMP/app/routing/osrm/data/versions/sample/20261228T000000Z/"* "$TMP/fixture$TMP/app/routing/osrm/data/versions/sample/20261228T000000Z/"

cat > "$TMP/bin/restic" <<'MOCK'
#!/usr/bin/env bash
printf '%s\n' "$*" >> "$RESTIC_CALL_LOG"
case "$1" in
  backup|forget|check) exit 0 ;;
  snapshots) printf '[{"id":"snapshot-test"}]\n' ;;
  restore)
    target=""
    previous=""
    for arg in "$@"; do
      [[ "$previous" == "--target" ]] && target="$arg"
      previous="$arg"
    done
    mkdir -p "$target"
    cp -a "$RESTORE_FIXTURE/." "$target/"
    ;;
  *) echo "Unexpected restic command: $*" >&2; exit 3 ;;
esac
MOCK
chmod +x "$TMP/bin/restic"

export PATH="$TMP/bin:$PATH"
export RESTIC_CALL_LOG="$TMP/restic.log" RESTORE_FIXTURE="$TMP/fixture"
export RESTIC_REPOSITORY="test-repository" RESTIC_PASSWORD_FILE="$TMP/password"
export SANMARYNAGO_APP_DIR="$TMP/app"
export ROUTING_REGISTRY_PATH="$TMP/app/routing/gateway/config/regions.json"
export OSRM_DATA_DIR="$TMP/app/routing/osrm/data"

bash "$SCRIPT_DIR/backup-routing.sh"
grep -q '^backup .*regions.json' "$TMP/restic.log"
grep -q '^backup .*20261228T000000Z' "$TMP/restic.log"
grep -q '^forget .*keep-daily 7' "$TMP/restic.log"

# A missing graph referenced by the live registry must stop the backup before Restic runs.
graph_file="$TMP/app/routing/osrm/data/versions/sample/20261228T000000Z/sample-graph.osrm"
mv "$graph_file" "$graph_file.missing"
if bash "$SCRIPT_DIR/backup-routing.sh" > "$TMP/missing-graph.log" 2>&1; then
  echo "Backup unexpectedly accepted a missing active graph." >&2
  exit 1
fi
mv "$graph_file.missing" "$graph_file"
grep -q "missing from completed OSRM versions" "$TMP/missing-graph.log"
[[ "$(grep -c '^backup ' "$TMP/restic.log")" -eq 1 ]]

# Exercise the default mktemp restore target and validate the restored active graph.
bash "$SCRIPT_DIR/verify-routing-backup.sh"
grep -q '^check$' "$TMP/restic.log"
grep -q '^restore latest' "$TMP/restic.log"
echo "Routing backup and restore verification tests passed."
