#!/usr/bin/env bash
set -euo pipefail

# Probe active regional OSRM containers locally and recover a single failed container.
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REGISTRY="${ROUTING_REGISTRY_PATH:-$ROOT/../gateway/config/regions.json}"
RETRIES="${OSRM_MONITOR_RETRIES:-15}"
DELAY="${OSRM_MONITOR_RETRY_DELAY_SECONDS:-2}"
COOLDOWN="${OSRM_MONITOR_COOLDOWN_SECONDS:-300}"
STATE_DIR="${OSRM_MONITOR_STATE_DIR:-/var/lib/sanmarynago-osrm-monitor}"
LOCK_FILE="${OSRM_MONITOR_LOCK_FILE:-/run/lock/sanmarynago-osrm-monitor.lock}"

[[ -s "$REGISTRY" ]] || { echo "Routing registry is missing or empty: $REGISTRY" >&2; exit 2; }
[[ "$RETRIES" =~ ^[1-9][0-9]*$ && "$DELAY" =~ ^[1-9][0-9]*$ && "$COOLDOWN" =~ ^[1-9][0-9]*$ ]] || { echo "Invalid monitor retry configuration." >&2; exit 2; }
for command in docker curl jq flock; do
  command -v "$command" >/dev/null 2>&1 || { echo "Missing required command: $command" >&2; exit 2; }
done

mkdir -p "$(dirname "$LOCK_FILE")" "$STATE_DIR"
exec 9>"$LOCK_FILE"
flock -n 9 || { echo "Another regional OSRM monitor run is active; skipping."; exit 0; }

jq -e '.regions | type == "array"' "$REGISTRY" >/dev/null || { echo "Invalid regions registry." >&2; exit 2; }
mapfile -t BACKENDS < <(jq -r '
  [
    (.regions[]? | select(.enabled != false)),
    (if (.crossRegion | type) == "object" and .crossRegion.enabled != false then .crossRegion else empty end)
  ][]
  | [.id, (.graphVersion // ""), (.healthCheckCoordinate[0] // ""), (.healthCheckCoordinate[1] // "")]
  | @tsv
' "$REGISTRY")

if (( ${#BACKENDS[@]} == 0 )); then
  echo "No enabled regional OSRM backends are registered."
  exit 0
fi

FAILED=0
for backend in "${BACKENDS[@]}"; do
  IFS=$'\t' read -r region graph_version lon lat <<< "$backend"
  [[ "$region" =~ ^[a-z0-9][a-z0-9-]{1,62}$ ]] || { echo "Invalid or missing backend id in registry." >&2; FAILED=1; continue; }
  if [[ ! "$lon" =~ ^-?[0-9]+([.][0-9]+)?$ || ! "$lat" =~ ^-?[0-9]+([.][0-9]+)?$ ]]; then
    echo "WARN $region: no valid healthCheckCoordinate; cannot monitor automatically."
    FAILED=1
    continue
  fi

  filters=(--filter "label=com.sanmarynago.role=osrm-region" --filter "label=com.sanmarynago.region-id=$region")
  if [[ -n "$graph_version" ]]; then
    filters+=(--filter "label=com.sanmarynago.graph-version=$graph_version")
  fi
  mapfile -t containers < <(docker ps -aq "${filters[@]}")
  if (( ${#containers[@]} != 1 )); then
    echo "FAIL $region: expected exactly one managed container for graph '${graph_version:-unspecified}', found ${#containers[@]}."
    FAILED=1
    continue
  fi

  container="${containers[0]}"
  inspect="$(docker inspect --format '{{.State.Running}}|{{index .Config.Labels "com.sanmarynago.local-port"}}' "$container")"
  running="${inspect%%|*}"
  port="${inspect#*|}"
  if [[ ! "$port" =~ ^[0-9]+$ ]] || (( port < 1024 || port > 65535 )); then
    echo "FAIL $region: container $container has no valid managed local-port label."
    FAILED=1
    continue
  fi

  probe() {
    curl -fsS --max-time 3 "http://127.0.0.1:$port/nearest/v1/driving/$lon,$lat?number=1" |
      jq -e '.code == "Ok" and (.waypoints | length > 0)' >/dev/null
  }
  wait_for_probe() {
    local attempt
    for ((attempt=1; attempt<=RETRIES; attempt++)); do
      if probe; then return 0; fi
      sleep "$DELAY"
    done
    return 1
  }

  if [[ "$running" == "true" ]] && probe; then
    echo "OK $region: local OSRM nearest probe passed."
    continue
  fi

  state_file="$STATE_DIR/$region.last-recovery"
  now="$(date +%s)"
  if [[ -s "$state_file" ]]; then
    last_recovery="$(cat "$state_file")"
    if [[ "$last_recovery" =~ ^[0-9]+$ ]] && (( now - last_recovery < COOLDOWN )); then
      echo "WARN $region: recovery cooldown is active; last attempt was $((now - last_recovery)) seconds ago."
      FAILED=1
      continue
    fi
  fi

  if [[ "$running" != "true" ]]; then
    echo "RECOVER $region: starting stopped container $container."
    docker start "$container" >/dev/null
  else
    echo "RECOVER $region: local OSRM probe failed; restarting container $container."
    docker restart "$container" >/dev/null
  fi
  printf '%s\\n' "$now" > "$state_file"

  if wait_for_probe; then
    echo "RECOVERED $region: OSRM nearest probe passed after container recovery."
  else
    echo "FAIL $region: OSRM remains unhealthy after one recovery attempt; inspect docker logs $container." >&2
    FAILED=1
  fi
done

exit "$FAILED"
