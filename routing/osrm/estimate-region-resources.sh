#!/usr/bin/env bash
set -euo pipefail

# Estimate host resources from the remote compressed OSM PBF size before downloading it.
# This is a conservative planning heuristic, not a guarantee for every OSM region/profile.
PBF_URL="${1:?Usage: estimate-region-resources.sh HTTPS_PBF_URL [DATA_DIRECTORY]}"
DATA_DIR="${2:-${OSRM_DATA_DIR:-$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/data}"
MIN_DISK_GB="${OSRM_MIN_DISK_GB:-30}"
MIN_RAM_GB="${OSRM_MIN_RAM_GB:-8}"
DISK_MULTIPLIER="${OSRM_DISK_MULTIPLIER:-5}"
RAM_MULTIPLIER="${OSRM_RAM_MULTIPLIER:-2}"
DISK_OVERHEAD_GB="${OSRM_DISK_OVERHEAD_GB:-10}"
RAM_OVERHEAD_GB="${OSRM_RAM_OVERHEAD_GB:-4}"
ALLOW_OVERRIDE="${OSRM_ALLOW_RESOURCE_OVERRIDE:-false}"
GIB=$((1024 * 1024 * 1024))

if [[ ! "$PBF_URL" =~ ^https://[^[:space:]]+\.osm\.pbf$ ]]; then
  echo "Provide an HTTPS URL ending in .osm.pbf." >&2; exit 2
fi
for value in "$MIN_DISK_GB" "$MIN_RAM_GB" "$DISK_MULTIPLIER" "$RAM_MULTIPLIER" "$DISK_OVERHEAD_GB"; do
  [[ "$value" =~ ^[0-9]+([.][0-9]+)?$ ]] || { echo "Resource settings must be non-negative numbers." >&2; exit 2; }
done
command -v curl >/dev/null 2>&1 || { echo "curl is required." >&2; exit 2; }
command -v df >/dev/null 2>&1 || { echo "df is required." >&2; exit 2; }

echo "Checking remote extract metadata (no map download)…"
HEADERS="$(curl -fsSIL --retry 2 --connect-timeout 10 --max-time 30 "$PBF_URL")" || {
  echo "Could not read extract headers. Check the URL/network; no file was downloaded." >&2; exit 2;
}
PBF_BYTES="$(printf '%s\n' "$HEADERS" | awk 'BEGIN{IGNORECASE=1} /^content-length:/ {gsub("\r",""); value=$2} END{print value}')"
[[ "$PBF_BYTES" =~ ^[0-9]+$ ]] && (( PBF_BYTES > 0 )) || {
  echo "The server did not provide a usable Content-Length. Cannot safely estimate resources without downloading the extract." >&2
  exit 2
}

DISK_ESTIMATE=$(( PBF_BYTES * 5 + DISK_OVERHEAD_GB * GIB ))
RAM_ESTIMATE=$(( PBF_BYTES * 2 + RAM_OVERHEAD_GB * GIB ))
MIN_DISK_BYTES=$(( MIN_DISK_GB * GIB ))
MIN_RAM_BYTES=$(( MIN_RAM_GB * GIB ))
(( DISK_ESTIMATE < MIN_DISK_BYTES )) && DISK_ESTIMATE=$MIN_DISK_BYTES
(( RAM_ESTIMATE < MIN_RAM_BYTES )) && RAM_ESTIMATE=$MIN_RAM_BYTES
# Multipliers are configurable; use awk for decimal multipliers without requiring bc.
DISK_ESTIMATE="$(awk -v b="$PBF_BYTES" -v m="$DISK_MULTIPLIER" -v o="$DISK_OVERHEAD_GB" -v g="$GIB" -v min="$MIN_DISK_GB" 'BEGIN{x=b*m+o*g; y=min*g; printf "%.0f", (x>y?x:y)}')"
RAM_ESTIMATE="$(awk -v b="$PBF_BYTES" -v m="$RAM_MULTIPLIER" -v o="$RAM_OVERHEAD_GB" -v g="$GIB" -v min="$MIN_RAM_GB" 'BEGIN{x=b*m+o*g; y=min*g; printf "%.0f", (x>y?x:y)}')"

PARENT_DIR="$DATA_DIR"
while [[ ! -d "$PARENT_DIR" && "$PARENT_DIR" != / ]]; do PARENT_DIR="$(dirname "$PARENT_DIR")"; done
DISK_AVAILABLE="$(df -PB1 "$PARENT_DIR" | awk 'NR==2 {print $4}')"
RAM_TOTAL_KB="$(awk '/MemTotal:/ {print $2}' /proc/meminfo)"
RAM_TOTAL_BYTES=$(( RAM_TOTAL_KB * 1024 ))

human(){ awk -v n="$1" 'BEGIN{printf "%.1f GiB", n/1073741824}'; }
echo
echo "Regional extract resource estimate"
echo "  PBF download:       $(human "$PBF_BYTES")"
echo "  Recommended disk:   $(human "$DISK_ESTIMATE") free at $PARENT_DIR"
echo "  Available disk:     $(human "$DISK_AVAILABLE")"
echo "  Recommended RAM:    $(human "$RAM_ESTIMATE") total"
echo "  Detected RAM:       $(human "$RAM_TOTAL_BYTES") total"
echo "  Estimation model:   max(minimum, PBF × disk multiplier + overhead); max(minimum, PBF × RAM multiplier + overhead)"
echo "  Defaults: disk ×5 + 10 GiB (minimum 30 GiB); RAM ×2 + 4 GiB (minimum 8 GiB)"
echo "  Note: heuristic only; graph complexity, profile, concurrent builds and retained versions affect actual needs."

ISSUES=0
if (( DISK_AVAILABLE < DISK_ESTIMATE )); then echo "[FAIL] Insufficient free disk for the recommended build headroom."; ISSUES=$((ISSUES+1)); else echo "[PASS] Disk headroom meets the estimate."; fi
if (( RAM_TOTAL_BYTES < RAM_ESTIMATE )); then echo "[FAIL] Installed RAM is below the recommended estimate."; ISSUES=$((ISSUES+1)); else echo "[PASS] Installed RAM meets the estimate."; fi
if (( ISSUES > 0 )); then
  if [[ "$ALLOW_OVERRIDE" == true ]]; then
    echo "[WARN] OSRM_ALLOW_RESOURCE_OVERRIDE=true: continuing despite resource warnings."
  else
    echo "Build blocked before download. Resize the host or explicitly set OSRM_ALLOW_RESOURCE_OVERRIDE=true to proceed at your own risk." >&2
    exit 1
  fi
fi
