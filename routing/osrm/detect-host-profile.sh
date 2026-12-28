#!/usr/bin/env bash
set -euo pipefail

# Print conservative Docker/OSRM resource settings for the current host.
# Output is shell-safe export statements; callers may eval this script's stdout.
CPU_COUNT="${OSRM_HOST_CPU_OVERRIDE:-$(nproc 2>/dev/null || getconf _NPROCESSORS_ONLN)}"
MEMORY_BYTES="${OSRM_HOST_MEMORY_BYTES_OVERRIDE:-}"
GIB=$((1024 * 1024 * 1024))
if [[ -z "$MEMORY_BYTES" ]]; then
  MEMORY_KB="$(awk '/MemTotal:/ {print $2}' /proc/meminfo)"
  MEMORY_BYTES=$((MEMORY_KB * 1024))
  # Respect a container memory cap when this script itself runs inside one.
  if [[ -r /sys/fs/cgroup/memory.max ]]; then
    CGROUP_LIMIT="$(cat /sys/fs/cgroup/memory.max)"
    if [[ "$CGROUP_LIMIT" =~ ^[0-9]+$ ]] && (( CGROUP_LIMIT > 0 && CGROUP_LIMIT < MEMORY_BYTES )); then MEMORY_BYTES="$CGROUP_LIMIT"; fi
  elif [[ -r /sys/fs/cgroup/memory/memory.limit_in_bytes ]]; then
    CGROUP_LIMIT="$(cat /sys/fs/cgroup/memory/memory.limit_in_bytes)"
    if [[ "$CGROUP_LIMIT" =~ ^[0-9]+$ ]] && (( CGROUP_LIMIT > 0 && CGROUP_LIMIT < MEMORY_BYTES )); then MEMORY_BYTES="$CGROUP_LIMIT"; fi
  fi
fi
[[ "$CPU_COUNT" =~ ^[0-9]+$ ]] && (( CPU_COUNT >= 1 )) || { echo "Cannot determine available CPU count." >&2; exit 2; }
[[ "$MEMORY_BYTES" =~ ^[0-9]+$ ]] && (( MEMORY_BYTES >= GIB )) || { echo "Cannot determine usable memory." >&2; exit 2; }

# Reserve at least 2 GiB (or 25% on larger machines) for the OS and shared services.
RESERVE_BYTES=$(( MEMORY_BYTES / 4 ))
(( RESERVE_BYTES < 2 * GIB )) && RESERVE_BYTES=$(( 2 * GIB ))
(( RESERVE_BYTES >= MEMORY_BYTES )) && RESERVE_BYTES=$(( MEMORY_BYTES / 3 ))
WORKLOAD_MEMORY=$(( MEMORY_BYTES - RESERVE_BYTES ))
(( WORKLOAD_MEMORY < GIB )) && WORKLOAD_MEMORY=$(( MEMORY_BYTES * 2 / 3 ))

# Leave one CPU for the host when possible; never configure more workers than memory can support.
if (( CPU_COUNT >= 3 )); then WORKLOAD_CPUS=$(( CPU_COUNT - 1 )); else WORKLOAD_CPUS=$CPU_COUNT; fi
MEMORY_WORKERS=$(( WORKLOAD_MEMORY / (2 * GIB) ))
(( MEMORY_WORKERS < 1 )) && MEMORY_WORKERS=1
THREADS="$WORKLOAD_CPUS"
(( THREADS > MEMORY_WORKERS )) && THREADS="$MEMORY_WORKERS"
(( THREADS > 16 )) && THREADS=16
(( THREADS < 1 )) && THREADS=1

# Build and runtime share the same conservative cap; runtime is further capped to 8 workers.
RUNTIME_THREADS="$THREADS"
(( RUNTIME_THREADS > 8 )) && RUNTIME_THREADS=8

cat <<EOF
export OSRM_BUILD_THREADS="$THREADS"
export OSRM_BUILD_CPUS="$WORKLOAD_CPUS"
export OSRM_BUILD_MEMORY_BYTES="$WORKLOAD_MEMORY"
export OSRM_RUNTIME_THREADS="$RUNTIME_THREADS"
export OSRM_RUNTIME_CPUS="$WORKLOAD_CPUS"
export OSRM_RUNTIME_MEMORY_BYTES="$WORKLOAD_MEMORY"
export OSRM_HOST_CPU_COUNT="$CPU_COUNT"
export OSRM_HOST_MEMORY_BYTES="$MEMORY_BYTES"
EOF

if [[ "${1:-}" != "--quiet" ]]; then
  awk -v c="$CPU_COUNT" -v m="$MEMORY_BYTES" -v r="$RESERVE_BYTES" -v w="$WORKLOAD_MEMORY" -v t="$THREADS" -v rt="$RUNTIME_THREADS" 'BEGIN {
    printf "[HOST PROFILE] CPUs: %d; usable RAM: %.1f GiB\n", c, m/1073741824;
    printf "[HOST PROFILE] Reserved for OS/shared services: %.1f GiB; Docker workload cap: %.1f GiB\n", r/1073741824, w/1073741824;
    printf "[HOST PROFILE] Build: %d threads / %d CPUs; runtime: %d threads / %d CPUs\n", t, c>2?c-1:c, rt, c>2?c-1:c;
  }' >&2
fi
