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
  inspect)
    if [[ "${DOCKER_RUNNING:-false}" == "true" ]]; then printf 'true|5101\n'; else printf 'false|5101\n'; fi
    ;;
  start) printf 'started:%s\n' "$2" >> "$DOCKER_ACTION_LOG" ;;
  restart) printf 'restarted:%s\n' "$2" >> "$DOCKER_ACTION_LOG" ;;
  *) echo "Unexpected docker call: $*" >&2; exit 2 ;;
esac
MOCK
cat > "$TMP/bin/curl" <<'MOCK'
#!/usr/bin/env bash
if [[ " $* " == *" -X POST "* ]]; then
  while (($#)); do
    if [[ "$1" == "--data-binary" ]]; then
      printf '%s\n' "$2" >> "$ALERT_PAYLOAD_LOG"
      break
    fi
    shift
  done
  exit 0
fi
if [[ "${CURL_MODE:-ok}" == "fail" ]]; then
  printf '{"code":"NoRoute","waypoints":[]}\n'
else
  printf '{"code":"Ok","waypoints":[{}]}\n'
fi
MOCK
chmod +x "$TMP/bin/docker" "$TMP/bin/curl"
export PATH="$TMP/bin:$PATH"
export ROUTING_REGISTRY_PATH="$TMP/registry.json"
export OSRM_MONITOR_LOCK_FILE="$TMP/run/monitor.lock"
export OSRM_MONITOR_STATE_DIR="$TMP/state"
export OSRM_MONITOR_COOLDOWN_SECONDS=3600
export OSRM_MONITOR_RETRIES=1 OSRM_MONITOR_RETRY_DELAY_SECONDS=1
export DOCKER_ACTION_LOG="$TMP/docker-actions.log"
export ALERT_PAYLOAD_LOG="$TMP/alerts.jsonl"

# A stopped container is started, then the recovery cooldown prevents a second action.
bash "$SCRIPT_DIR/monitor-region-backends.sh"
grep -q '^started:container-1$' "$DOCKER_ACTION_LOG"
bash "$SCRIPT_DIR/monitor-region-backends.sh" > "$TMP/second-run.log" || true
grep -qi "recovery cooldown is active" "$TMP/second-run.log"
[[ "$(wc -l < "$DOCKER_ACTION_LOG")" -eq 1 ]]

# An unresponsive running backend emits one unhealthy transition, then a recovery event.
rm -rf "$OSRM_MONITOR_STATE_DIR"
export OSRM_ALERT_WEBHOOK_URL="https://alerts.example.invalid/webhook"
export DOCKER_RUNNING=true CURL_MODE=fail
bash "$SCRIPT_DIR/monitor-region-backends.sh" > "$TMP/unhealthy.log" 2>&1 || true
grep -q '^restarted:container-1$' "$DOCKER_ACTION_LOG"
grep -q '"status":"unhealthy"' "$ALERT_PAYLOAD_LOG"
[[ "$(wc -l < "$ALERT_PAYLOAD_LOG")" -eq 1 ]]

export CURL_MODE=ok
bash "$SCRIPT_DIR/monitor-region-backends.sh" > "$TMP/recovered.log"
grep -q '"status":"recovered"' "$ALERT_PAYLOAD_LOG"
[[ "$(wc -l < "$ALERT_PAYLOAD_LOG")" -eq 2 ]]

echo "OSRM backend monitor recovery and alert tests passed."
