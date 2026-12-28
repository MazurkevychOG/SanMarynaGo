#!/usr/bin/env bash
set -euo pipefail

# Reserve a non-overcommitted runtime slice for one additional OSRM region.
# Existing managed containers are never resized or restarted by this helper.
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PROFILE="$(bash "$ROOT/detect-host-profile.sh" --quiet)"
eval "$PROFILE"

for command in docker; do command -v "$command" >/dev/null 2>&1 || { echo "Missing required command: $command" >&2; exit 2; }; done
REGION_ID="${1:-}"
[[ "$REGION_ID" =~ ^[a-z0-9][a-z0-9-]{1,62}$ ]] || { echo "Usage: allocate-runtime-resources.sh REGION_ID" >&2; exit 2; }

GIB=$((1024 * 1024 * 1024))
USED_THREADS=0
USED_CPUS=0
USED_MEMORY=0
mapfile -t CONTAINERS < <(docker ps -aq --filter "label=com.sanmarynago.role=osrm-region")
for container in "${CONTAINERS[@]}"; do
  labels="$(docker inspect --format '{{index .Config.Labels "com.sanmarynago.runtime-threads"}}|{{index .Config.Labels "com.sanmarynago.runtime-cpus"}}|{{index .Config.Labels "com.sanmarynago.runtime-memory-bytes"}}|{{index .Config.Labels "com.sanmarynago.region-id"}}' "$container")"
  IFS='|' read -r threads cpus memory region <<< "$labels"
  if [[ ! "$threads" =~ ^[1-9][0-9]*$ || ! "$cpus" =~ ^[1-9][0-9]*([.][0-9]+)?$ || ! "$memory" =~ ^[1-9][0-9]*$ ]]; then
    echo "Cannot safely allocate resources: managed container $container ($region) lacks valid runtime allocation labels. Review and migrate it manually; no container was changed." >&2
    exit 3
  fi
  USED_THREADS=$((USED_THREADS + threads))
  USED_CPUS="$(awk -v a="$USED_CPUS" -v b="$cpus" 'BEGIN{printf "%.3f",a+b}')"
  USED_MEMORY=$((USED_MEMORY + memory))
done

REMAINING_THREADS=$((OSRM_RUNTIME_THREADS - USED_THREADS))
REMAINING_MEMORY=$((OSRM_RUNTIME_MEMORY_BYTES - USED_MEMORY))
REMAINING_CPUS="$(awk -v total="$OSRM_RUNTIME_CPUS" -v used="$USED_CPUS" 'BEGIN{v=total-used; if(v<0)v=0; printf "%.3f",v}')"
THREADS="$REMAINING_THREADS"
(( THREADS > 8 )) && THREADS=8
CPU_THREADS="$(awk -v n="$REMAINING_CPUS" 'BEGIN{printf "%d",n}')"
(( THREADS > CPU_THREADS )) && THREADS="$CPU_THREADS"
MEMORY_THREADS=$(( REMAINING_MEMORY / (2 * GIB) ))
if (( MEMORY_THREADS < 1 )) && (( USED_MEMORY == 0 && REMAINING_MEMORY >= GIB )); then MEMORY_THREADS=1; fi
(( THREADS > MEMORY_THREADS )) && THREADS="$MEMORY_THREADS"
(( THREADS >= 1 )) || {
  echo "No safe OSRM runtime capacity remains for region $REGION_ID. Host budget: $OSRM_RUNTIME_THREADS threads, $OSRM_RUNTIME_CPUS CPUs, $OSRM_RUNTIME_MEMORY_BYTES bytes; already reserved: $USED_THREADS threads, $USED_CPUS CPUs, $USED_MEMORY bytes. Add host capacity or schedule regions separately." >&2
  exit 4
}
ALLOCATED_THREADS="$THREADS"
ALLOCATED_CPUS="$(awk -v n="$THREADS" -v remaining="$REMAINING_CPUS" 'BEGIN{v=n; if(v>remaining)v=remaining; printf "%.3f",v}')"
ALLOCATED_MEMORY=$(( THREADS * 2 * GIB ))
(( ALLOCATED_MEMORY > REMAINING_MEMORY )) && ALLOCATED_MEMORY="$REMAINING_MEMORY"

cat <<EOF
export OSRM_ALLOCATED_THREADS="$ALLOCATED_THREADS"
export OSRM_ALLOCATED_CPUS="$ALLOCATED_CPUS"
export OSRM_ALLOCATED_MEMORY_BYTES="$ALLOCATED_MEMORY"
EOF
echo "[OSRM ALLOCATION] $REGION_ID: $ALLOCATED_THREADS thread(s), $ALLOCATED_CPUS CPU(s), $ALLOCATED_MEMORY bytes; existing managed regions: ${#CONTAINERS[@]}." >&2
