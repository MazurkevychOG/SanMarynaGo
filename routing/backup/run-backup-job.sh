#!/usr/bin/env bash
set -uo pipefail
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
STATE_DIR="${ROUTING_BACKUP_STATE_DIR:-/var/lib/sanmarynago-routing-backup}"
JOB="${1:-}"
case "$JOB" in
  backup) SCRIPT="${ROUTING_BACKUP_SCRIPT_OVERRIDE:-$SCRIPT_DIR/backup-routing.sh}"; STATUS_FILE="$STATE_DIR.backup-status"; SUCCESS_EVENT=backup_succeeded; FAILURE_EVENT=backup_failed ;;
  verify) SCRIPT="${ROUTING_BACKUP_SCRIPT_OVERRIDE:-$SCRIPT_DIR/verify-routing-backup.sh}"; STATUS_FILE="$STATE_DIR.verify-status"; SUCCESS_EVENT=restore_verification_succeeded; FAILURE_EVENT=restore_verification_failed ;;
  *) echo "Usage: $0 backup|verify" >&2; exit 2 ;;
esac
mkdir -p "$STATE_DIR"
previous=""
[[ -s "$STATUS_FILE" ]] && previous="$(cat "$STATUS_FILE")"
echo "Starting routing $JOB job."
if bash "$SCRIPT"; then
  printf 'healthy\n' > "$STATUS_FILE"
  if [[ "$previous" != "healthy" ]]; then
    bash "$SCRIPT_DIR/backup-alert.sh" "$SUCCESS_EVENT" "The $JOB job completed successfully." || echo "WARN: success notification could not be delivered." >&2
  else
    echo "The $JOB job is healthy; no repeat success notification sent."
  fi
  exit 0
else
  result=$?
  printf 'failed\n' > "$STATUS_FILE"
  bash "$SCRIPT_DIR/backup-alert.sh" "$FAILURE_EVENT" "The $JOB job failed with exit code $result. Inspect sanmarynago-routing-backup-$JOB.service journal." || echo "WARN: failure notification could not be delivered." >&2
  exit "$result"
fi
