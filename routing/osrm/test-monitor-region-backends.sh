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
  ps) printf 'container-1\n' ;;
  inspect) printf 'false|5101\n' ;;
  start) printf 'started:%s\n' "$2" >> "$DOCKER_ACTION_LOG" ;;
  restart) printf 'restarted:%s\n' "$2" >> "$DOCKER_ACTION_LOG" ;;
  *) echo "Unexpected docker call: $*" >&2; exit 2 ;;
esac
MOCK
cat > "$TMP/bin/curl" <<'MOCK'
#!/usr/bin/env bash
printf '{"code":"Ok","waypoints":[{}]}\n'
MOCK
chmod +x "$TMP/bin/docker" "$TMP/bin/curl"
export PATH="$TMP/bin:$PATH"
export ROUTING_REGISTRY_PATH="$TMP/registry.json"
export OSRM_MONITOR_LOCK_FILE="$TMP/run/monitor.lock"
export OSRM_MONITOR_STATE_DIR="$TMP/state"
export OSRM_MONITOR_COOLDOWN_SECONDS=3600
export OSRM_MONITOR_RETRIES=1 OSRM_MONITOR_RETRY_DELAY_SECONDS=1
export DOCKER_ACTION_LOG="$TMP/docker-actions.log"
bash "$SCRIPT_DIR/monitor-region-backends.sh"
grep -q '^started:container-1
echo "OSRM backend monitor recovery tests passed."
 "$DOCKER_ACTION_LOG"
bash "$SCRIPT_DIR/monitor-region-backends.sh" > "$TMP/second-run.log" || true
grep -q "recovery cooldown is active" "$TMP/second-run.log"
[[ "$(wc -l < "$DOCKER_ACTION_LOG")" -eq 1 ]]
echo "OSRM backend monitor recovery tests passed."
