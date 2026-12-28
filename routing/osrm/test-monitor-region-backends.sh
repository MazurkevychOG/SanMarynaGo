#!/usr/bin/env bash
set -euo pipefail
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT
mkdir -p "$TMP/bin" "$TMP/run"
cat > "$TMP/registry.json" <<'JSON'
{"regions":[{"id":"sample","enabled":true,"graphVersion":"sample-graph","healthCheckCoordinate":[10,20]}],"crossRegion":null}
JSON
cat > "$TMP/bin/docker" <<'MOCK'
#!/usr/bin/env bash
case "$1" in
  ps)
    printf 'container-1\\n'
    ;;
  inspect)
    printf 'false|5101\\n'
    ;;
  start)
    printf 'started:%s\\n' "$2" >> "$DOCKER_ACTION_LOG"
    ;;
  restart)
    printf 'restarted:%s\\n' "$2" >> "$DOCKER_ACTION_LOG"
    ;;
  *)
    echo "Unexpected docker call: $*" >&2
    exit 2
    ;;
esac
MOCK
cat > "$TMP/bin/curl" <<'MOCK'
#!/usr/bin/env bash
exit 0
MOCK
chmod +x "$TMP/bin/docker" "$TMP/bin/curl"
export PATH="$TMP/bin:$PATH"
export ROUTING_REGISTRY_PATH="$TMP/registry.json"
export OSRM_MONITOR_LOCK_FILE="$TMP/run/monitor.lock"
export OSRM_MONITOR_RETRIES=1 OSRM_MONITOR_RETRY_DELAY_SECONDS=1
export DOCKER_ACTION_LOG="$TMP/docker-actions.log"
bash "$SCRIPT_DIR/monitor-region-backends.sh"
grep -q '^started:container-1$' "$DOCKER_ACTION_LOG"
echo "OSRM backend monitor recovery tests passed."
