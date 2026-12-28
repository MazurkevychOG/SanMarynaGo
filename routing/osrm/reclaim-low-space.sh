#!/usr/bin/env bash
set -euo pipefail
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
DATA_DIR="${OSRM_DATA_DIR:-$ROOT/data}"
MIN_FREE_GIB="${OSRM_RETENTION_MIN_FREE_GIB:-20}"
KEEP="${OSRM_KEEP_VERSIONS:-3}"
[[ "$MIN_FREE_GIB" =~ ^[1-9][0-9]*$ && "$KEEP" =~ ^[1-9][0-9]*$ ]] || { echo "Invalid OSRM retention settings." >&2; exit 2; }
[[ -d "$DATA_DIR/versions" ]] || { echo "No versioned OSRM graphs found; nothing to reclaim."; exit 0; }
available_kib="$(df -Pk "$DATA_DIR" | tail -n 1 | awk '{print $4}')"
available_bytes=$((available_kib * 1024))
target_bytes=$((MIN_FREE_GIB * 1073741824))
if (( available_bytes >= target_bytes )); then
  echo "Storage reserve is healthy: $((available_bytes/1073741824)) GiB free; target ${MIN_FREE_GIB} GiB. No cleanup required."
  exit 0
fi
echo "Low-space cleanup triggered: $((available_bytes/1073741824)) GiB free; target ${MIN_FREE_GIB} GiB."
shopt -s nullglob
for dataset_dir in "$DATA_DIR"/versions/*; do
  [[ -d "$dataset_dir" ]] || continue
  dataset="${dataset_dir##*/}"
  echo "Applying safe retention for dataset $dataset"
  bash "$ROOT/manage-region-versions.sh" "$dataset" --keep "$KEEP" --min-free-gib "$MIN_FREE_GIB" --apply
  available_kib="$(df -Pk "$DATA_DIR" | tail -n 1 | awk '{print $4}')"
  available_bytes=$((available_kib * 1024))
  (( available_bytes >= target_bytes )) && { echo "Storage reserve restored; stopping cleanup."; exit 0; }
done
echo "WARNING: safe cleanup could not restore the configured free-space reserve. Protected graphs were not removed." >&2
exit 0
