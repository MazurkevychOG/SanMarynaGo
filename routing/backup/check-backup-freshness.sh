#!/usr/bin/env bash
set -euo pipefail
STATE_DIR="${ROUTING_BACKUP_STATE_DIR:-/var/lib/sanmarynago-routing-backup}"
MAX_AGE="${ROUTING_BACKUP_MAX_AGE_SECONDS:-129600}"
REPEAT="${ROUTING_BACKUP_STALE_REPEAT_SECONDS:-86400}"
TAG="${RESTIC_BACKUP_TAG:-sanmarynago-routing}"
die() { echo "ERROR: $*" >&2; exit 2; }
[[ "$MAX_AGE" =~ ^[1-9][0-9]*$ && "$REPEAT" =~ ^[1-9][0-9]*$ ]] || die "Invalid backup freshness intervals."
for command in restic jq date; do command -v "$command" >/dev/null 2>&1 || die "Missing required command: $command"; done
[[ -n "${RESTIC_REPOSITORY:-}" ]] || die "RESTIC_REPOSITORY is not configured."
[[ -n "${RESTIC_PASSWORD_FILE:-}" && -r "$RESTIC_PASSWORD_FILE" ]] || die "RESTIC_PASSWORD_FILE must point to a readable password file."
mkdir -p "$STATE_DIR"
status_file="$STATE_DIR/freshness-status"
last_alert_file="$STATE_DIR/freshness-last-alert"
now="$(date +%s)"
snapshots="$(restic snapshots --json --latest 1 --tag "$TAG")" || die "Unable to query the remote Restic repository."
snapshot_time="$(printf '%s' "$snapshots" | jq -r 'if type == "array" and length > 0 then .[0].time // empty else empty end')"
if [[ -z "$snapshot_time" ]]; then
  age=$((MAX_AGE + 1))
  detail="No successful routing backup snapshot exists in the configured Restic repository."
else
  snapshot_epoch="$(date -d "$snapshot_time" +%s 2>/dev/null)" || die "Restic returned an invalid snapshot timestamp."
  age=$((now - snapshot_epoch))
  (( age < 0 )) && age=0
  detail="Latest routing backup is $age seconds old (maximum allowed: $MAX_AGE seconds)."
fi
previous=""
[[ -s "$status_file" ]] && previous="$(cat "$status_file")"
if (( age > MAX_AGE )); then
  printf 'stale\n' > "$status_file"
  last_alert=0
  [[ -s "$last_alert_file" ]] && last_alert="$(cat "$last_alert_file")"
  if [[ "$previous" != "stale" ]] || [[ ! "$last_alert" =~ ^[0-9]+$ ]] || (( now - last_alert >= REPEAT )); then
    if bash "$(dirname "${BASH_SOURCE[0]}")/backup-alert.sh" backup_stale "$detail"; then
      printf '%s\n' "$now" > "$last_alert_file"
    else
      echo "WARN: stale-backup alert delivery failed." >&2
    fi
  else
    echo "Backup remains stale; repeat alert interval has not elapsed."
  fi
  exit 1
fi
printf 'fresh\n' > "$status_file"
if [[ "$previous" == "stale" ]]; then
  bash "$(dirname "${BASH_SOURCE[0]}")/backup-alert.sh" backup_fresh "$detail" || echo "WARN: backup recovery notification could not be delivered." >&2
fi
echo "BACKUP-FRESH: $detail"
