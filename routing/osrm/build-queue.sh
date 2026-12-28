#!/usr/bin/env bash
# Source this file, then call osrm_acquire_build_queue_lock DATA_DIR [WAIT_SECONDS].
# File descriptor 7 remains locked in the calling shell until that shell exits.
osrm_acquire_build_queue_lock() {
  local data_dir="${1:?OSRM data directory is required}"
  local wait_seconds="${2:-${OSRM_BUILD_QUEUE_WAIT_SECONDS:-86400}}"
  local lock_file="${OSRM_BUILD_QUEUE_LOCK_FILE:-$data_dir/.locks/global-build.lock}"

  [[ "$wait_seconds" =~ ^[0-9]+$ ]] || {
    echo "OSRM_BUILD_QUEUE_WAIT_SECONDS must be a non-negative integer." >&2
    return 2
  }
  command -v flock >/dev/null 2>&1 || {
    echo "Missing required command: flock." >&2
    return 2
  }
  mkdir -p "$(dirname "$lock_file")"
  exec 7>"$lock_file"

  if flock -n 7; then
    echo "[BUILD QUEUE] Build slot acquired." >&2
    return 0
  fi

  echo "[BUILD QUEUE] Another regional graph build is active; waiting (timeout: ${wait_seconds}s)." >&2
  if ! flock -w "$wait_seconds" 7; then
    echo "[BUILD QUEUE] Wait limit reached; this build was not started. Retry later." >&2
    return 75
  fi
  echo "[BUILD QUEUE] Build slot acquired after waiting." >&2
}
