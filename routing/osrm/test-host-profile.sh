#!/usr/bin/env bash
set -euo pipefail
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
GIB=$((1024 * 1024 * 1024))

PROFILE="$(OSRM_HOST_CPU_OVERRIDE=4 OSRM_HOST_MEMORY_BYTES_OVERRIDE=$((8 * GIB)) bash "$ROOT/detect-host-profile.sh" --quiet)"
eval "$PROFILE"
[[ "$OSRM_BUILD_THREADS" == 3 ]]
[[ "$OSRM_BUILD_CPUS" == 3 ]]
[[ "$OSRM_RUNTIME_THREADS" == 3 ]]
[[ "$OSRM_BUILD_MEMORY_BYTES" == $((6 * GIB)) ]]

PROFILE="$(OSRM_HOST_CPU_OVERRIDE=2 OSRM_HOST_MEMORY_BYTES_OVERRIDE=$((4 * GIB)) bash "$ROOT/detect-host-profile.sh" --quiet)"
eval "$PROFILE"
[[ "$OSRM_BUILD_THREADS" == 1 ]]
[[ "$OSRM_BUILD_CPUS" == 2 ]]
[[ "$OSRM_RUNTIME_THREADS" == 1 ]]
[[ "$OSRM_BUILD_MEMORY_BYTES" == $((2 * GIB)) ]]

echo "Adaptive host profile tests passed."
