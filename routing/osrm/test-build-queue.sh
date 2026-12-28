#!/usr/bin/env bash
set -euo pipefail
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT
DATA="$TMP/data"
mkdir -p "$DATA/.locks"

# An uncontended build obtains the global slot immediately.
bash -c 'source "$1"; osrm_acquire_build_queue_lock "$2" 1' _ "$SCRIPT_DIR/build-queue.sh" "$DATA" 2>"$TMP/first.log"
grep -q 'Build slot acquired' "$TMP/first.log"

# A second build waits while the first process owns the global slot.
bash -c 'source "$1"; osrm_acquire_build_queue_lock "$2" 3; sleep 1' _ "$SCRIPT_DIR/build-queue.sh" "$DATA" 2>"$TMP/holder.log" &
HOLDER_PID=$!
for _ in $(seq 1 50); do
  grep -q 'Build slot acquired' "$TMP/holder.log" 2>/dev/null && break
  sleep 0.05
done
bash -c 'source "$1"; osrm_acquire_build_queue_lock "$2" 3' _ "$SCRIPT_DIR/build-queue.sh" "$DATA" 2>"$TMP/waiter.log"
grep -q 'waiting' "$TMP/waiter.log"
grep -q 'acquired after waiting' "$TMP/waiter.log"
wait "$HOLDER_PID"

# A build exceeding its configured wait limit exits safely without taking the slot.
bash -c 'source "$1"; osrm_acquire_build_queue_lock "$2" 3; sleep 2' _ "$SCRIPT_DIR/build-queue.sh" "$DATA" 2>"$TMP/holder2.log" &
HOLDER_PID=$!
for _ in $(seq 1 50); do
  grep -q 'Build slot acquired' "$TMP/holder2.log" 2>/dev/null && break
  sleep 0.05
done
if bash -c 'source "$1"; osrm_acquire_build_queue_lock "$2" 1' _ "$SCRIPT_DIR/build-queue.sh" "$DATA" >/dev/null 2>"$TMP/timeout.log"; then
  echo "Expected the queue wait timeout to reject the build." >&2
  kill "$HOLDER_PID" 2>/dev/null || true
  exit 1
else
  STATUS=$?
  [[ "$STATUS" == 75 ]]
fi
grep -q 'Wait limit reached' "$TMP/timeout.log"
wait "$HOLDER_PID"
echo "OSRM global build queue tests passed."
