#!/usr/bin/env bash
set -euo pipefail
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT

GRAPH_DIR="$TMP/app/routing/osrm/data/versions/sample/20261228T000000Z"
FIXTURE_GRAPH_DIR="$TMP/fixture$GRAPH_DIR"
mkdir -p "$TMP/bin" "$TMP/app/routing/gateway/config" "$GRAPH_DIR" \
  "$TMP/fixture$TMP/app/routing/gateway/config" "$FIXTURE_GRAPH_DIR" \
  "$TMP/app/routing/osrm"
cp "$SCRIPT_DIR/../gateway/validate-registry.mjs" "$TMP/app/routing/gateway/validate-registry.mjs"
cp "$SCRIPT_DIR/../osrm/verify-built-graph.sh" "$TMP/app/routing/osrm/verify-built-graph.sh"
cp "$SCRIPT_DIR/../osrm/verify-osrm-image.sh" "$TMP/app/routing/osrm/verify-osrm-image.sh"
mkdir -p "$TMP/app/routing/backup"
cp "$SCRIPT_DIR/verify-restored-osrm-runtime.sh" "$TMP/app/routing/backup/verify-restored-osrm-runtime.sh"
cp "$SCRIPT_DIR/../osrm/validate-coverage-suite.mjs" "$TMP/app/routing/osrm/validate-coverage-suite.mjs"
printf 'test-password\n' > "$TMP/password"
printf '{"regions":[{"id":"sample","enabled":true,"baseUrl":"https://router.example.net","bounds":[0,0,5,5],"graphVersion":"sample-graph"}],"crossRegion":null}\n' > "$TMP/app/routing/gateway/config/regions.json"
for suffix in "" ".partition" ".cells" ".cell_metrics" ".properties" ".names"; do
  printf 'fixture-%s\n' "$suffix" > "$GRAPH_DIR/sample-graph.osrm$suffix"
done
make_manifest() {
  local dir="$1" output="$2"
  local entries=()
  while IFS= read -r -d '' file; do
    local name size hash
    name="$(basename "$file")"; size="$(stat -c '%s' "$file")"; hash="$(sha256sum "$file" | awk '{print $1}')"
    entries+=( "$(jq -n --arg name "$name" --argjson size "$size" --arg sha "$hash" '{name:$name,sizeBytes:$size,sha256:$sha}')" )
  done < <(find "$dir" -maxdepth 1 -type f -name 'sample-graph.osrm*' -print0)
  printf '%s\n' "${entries[@]}" | jq -s '{
    graphVersion:"sample-graph",coverageStatus:"validated",
    coverageTest:{
      status:"passed",testCount:3,requiredTypes:["urban","rural","inter-settlement"],
      results:[
        {id:"urban-1",type:"urban",origin:"1,1",destination:"1.01,1.01"},
        {id:"rural-1",type:"rural",origin:"2,2",destination:"2.01,2.01"},
        {id:"between-1",type:"inter-settlement",origin:"3,3",destination:"3.01,3.01"}
      ]
    },
    graphIntegrityStatus:"verified",graphFiles:.
  } + {
    osrmImage:"ghcr.io/project-osrm/osrm-backend:latest",
    osrmImageId:"sha256:aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa",
    osrmImageDigest:"ghcr.io/project-osrm/osrm-backend@sha256:bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb"
  }' > "$output"
}
make_manifest "$GRAPH_DIR" "$GRAPH_DIR/manifest.json"
cp "$GRAPH_DIR/"* "$FIXTURE_GRAPH_DIR/"
cp "$TMP/app/routing/gateway/config/regions.json" "$TMP/fixture$TMP/app/routing/gateway/config/regions.json"

cat > "$TMP/bin/restic" <<'MOCK'
#!/usr/bin/env bash
printf '%s\n' "$*" >> "$RESTIC_CALL_LOG"
case "$1" in
  backup|forget|check) exit 0 ;;
  snapshots) printf '[{"id":"snapshot-test"}]\n' ;;
  restore)
    target=""; previous=""
    for arg in "$@"; do [[ "$previous" == "--target" ]] && target="$arg"; previous="$arg"; done
    mkdir -p "$target"; cp -a "$RESTORE_FIXTURE/." "$target/"
    if [[ "${RESTORE_TAMPER:-false}" == true ]]; then
      find "$target" -type f -name 'sample-graph.osrm' -exec sh -c 'printf 'tamper!!!' > "$1"' _ {} \;
    fi
    ;;
  *) echo "Unexpected restic command: $*" >&2; exit 3 ;;
esac
MOCK
cat > "$TMP/bin/docker" <<'MOCK'
#!/usr/bin/env bash
if [[ "$1" == "run" ]]; then
  node "$OSRM_RUNTIME_TEST_FIXTURE_SERVER" "$OSRM_RUNTIME_TEST_PORT" >/dev/null 2>&1 &
  echo $! > "$OSRM_RUNTIME_TEST_PID_FILE"
  echo "fixture-container"; exit 0
fi
if [[ "$1" == "port" ]]; then echo "127.0.0.1:$OSRM_RUNTIME_TEST_PORT"; exit 0; fi
if [[ "$1" == "rm" ]]; then
  [[ -f "$OSRM_RUNTIME_TEST_PID_FILE" ]] && kill "$(cat "$OSRM_RUNTIME_TEST_PID_FILE")" 2>/dev/null || true
  exit 0
fi
[[ "$1" == "image" && "$2" == "inspect" ]] || exit 9
if [[ "$4" == "--format" && "$5" == "{{.Id}}" ]]; then
  printf '%s\n' "${MOCK_IMAGE_ID:-sha256:aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa}"; exit 0
fi
if [[ "$4" == "--format" && "$5" == "{{range .RepoDigests}}{{println .}}{{end}}" ]]; then
  printf '%s\n' "${MOCK_IMAGE_DIGEST:-ghcr.io/project-osrm/osrm-backend@sha256:bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb}"; exit 0
fi
exit 8
MOCK
chmod +x "$TMP/bin/restic" "$TMP/bin/docker"

export PATH="$TMP/bin:$PATH"
export RESTIC_CALL_LOG="$TMP/restic.log" RESTORE_FIXTURE="$TMP/fixture"
export RESTIC_REPOSITORY="test-repository" RESTIC_PASSWORD_FILE="$TMP/password"
export SANMARYNAGO_APP_DIR="$TMP/app"
export ROUTING_REGISTRY_PATH="$TMP/app/routing/gateway/config/regions.json"
export OSRM_DATA_DIR="$TMP/app/routing/osrm/data"
export OSRM_BACKUP_RUNTIME_TEST=true
export OSRM_RUNTIME_TEST_FIXTURE_SERVER="$SCRIPT_DIR/test-osrm-runtime-server.mjs"
export OSRM_RUNTIME_TEST_PORT=43187
export OSRM_RUNTIME_TEST_PID_FILE="$TMP/runtime-server.pid"

bash "$SCRIPT_DIR/backup-routing.sh"
grep -q '^backup .*regions.json' "$TMP/restic.log"
grep -q '^backup .*20261228T000000Z' "$TMP/restic.log"
grep -q '^forget .*keep-daily 7' "$TMP/restic.log"

# A missing graph referenced by the live registry must stop the backup before Restic runs.
graph_file="$GRAPH_DIR/sample-graph.osrm"
mv "$graph_file" "$graph_file.missing"
if bash "$SCRIPT_DIR/backup-routing.sh" > "$TMP/missing-graph.log" 2>&1; then
  echo "Backup unexpectedly accepted a missing active graph." >&2; exit 1
fi
mv "$graph_file.missing" "$graph_file"
grep -q "missing from completed OSRM versions" "$TMP/missing-graph.log"
[[ "$(grep -c '^backup ' "$TMP/restic.log")" -eq 1 ]]

# Restore succeeds only when all graph files and the exact image identity verify.
bash "$SCRIPT_DIR/verify-routing-backup.sh" > "$TMP/restore-ok.log"
grep -q '^check$' "$TMP/restic.log"
grep -q 'RESTORE-OK graph=sample-graph' "$TMP/restore-ok.log"
grep -q 'SHA-256 and OSRM image verified' "$TMP/restore-ok.log"

# Corrupt bytes in the restored primary graph: SHA-256 verification must fail.
if RESTORE_TAMPER=true bash "$SCRIPT_DIR/verify-routing-backup.sh" > "$TMP/restore-tampered.log" 2>&1; then
  echo "Restore verification accepted a corrupted graph." >&2; exit 1
fi
grep -q 'SHA-256 mismatch' "$TMP/restore-tampered.log"

# A changed local OSRM image must fail even when restored graph bytes are correct.
if MOCK_IMAGE_ID="sha256:cccccccccccccccccccccccccccccccccccccccccccccccccccccccccccccccc" bash "$SCRIPT_DIR/verify-routing-backup.sh" > "$TMP/restore-image-mismatch.log" 2>&1; then
  echo "Restore verification accepted a mismatched OSRM image." >&2; exit 1
fi
grep -q 'OSRM image mismatch' "$TMP/restore-image-mismatch.log"

grep -q 'RUNTIME-OK graph=sample-graph' "$TMP/restore-ok.log"
echo "Routing backup, restore integrity and restored OSRM runtime tests passed."
