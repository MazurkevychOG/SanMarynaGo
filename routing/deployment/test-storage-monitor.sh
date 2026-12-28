#!/usr/bin/env bash
set -euo pipefail
ROOT="$(cd "$(dirname "$0")" && pwd)"
TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT
mkdir -p "$TMP/bin" "$TMP/osrm-data"
printf 'test graph data\n' > "$TMP/osrm-data/sample.osrm"
cat > "$TMP/bin/df" <<'MOCK'
#!/usr/bin/env bash
if [[ "$1" == "-Pi" ]]; then
  printf 'Filesystem Inodes IUsed IFree IUse%% Mounted on\n'
  printf '/dev/mock 100000 1000 %s %s /mock\n' "${MOCK_INODES_FREE:-99000}" "${MOCK_INODES_USED_PERCENT:-1}%"
else
  printf 'Filesystem 1024-blocks Used Available Capacity Mounted on\n'
  printf '/dev/mock 100000000 %s %s %s /mock\n' "${MOCK_USED_KB:-50000000}" "${MOCK_AVAILABLE_KB:-50000000}" "${MOCK_USED_PERCENT:-50}%"
fi
MOCK
chmod +x "$TMP/bin/df"
export PATH="$TMP/bin:$PATH"
export OSRM_DATA_DIR="$TMP/osrm-data"
export STORAGE_MONITOR_STATE_DIR="$TMP/state"
export STORAGE_MIN_FREE_GIB=20
export STORAGE_WARNING_FREE_PERCENT=20
export STORAGE_CRITICAL_FREE_PERCENT=10
export STORAGE_NOW_EPOCH=1798488000
run_monitor(){ bash "$ROOT/monitor-storage-capacity.sh"; }

# Healthy filesystem is measured and sampled.
run_monitor > "$TMP/healthy.log"
grep -q 'free 50%' "$TMP/healthy.log"

# Critical free-space and inode pressure are reported.
export MOCK_AVAILABLE_KB=1000000
export MOCK_USED_PERCENT=99
export MOCK_INODES_FREE=100
export MOCK_INODES_USED_PERCENT=99
export STORAGE_NOW_EPOCH=1798574400
run_monitor > "$TMP/critical.log"
grep -q 'ADMIN ALERT.*storage_critical' "$TMP/critical.log"

# Same state is deduplicated on the next check.
export STORAGE_NOW_EPOCH=1798660800
run_monitor > "$TMP/repeat.log"
! grep -q 'ADMIN ALERT' "$TMP/repeat.log"

# Recovery emits a single recovery notification.
export MOCK_AVAILABLE_KB=50000000
export MOCK_USED_PERCENT=50
export MOCK_INODES_FREE=99000
export MOCK_INODES_USED_PERCENT=1
export STORAGE_NOW_EPOCH=1798747200
run_monitor > "$TMP/recovery.log"
grep -q 'ADMIN ALERT.*recovered' "$TMP/recovery.log"

echo "Storage capacity monitor tests passed."
