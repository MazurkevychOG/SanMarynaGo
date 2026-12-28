#!/usr/bin/env bash
set -euo pipefail
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT
mkdir -p "$TMP/bin" "$TMP/state"
printf 'test-password\n' > "$TMP/password"
cat > "$TMP/bin/curl" <<'MOCK'
#!/usr/bin/env bash
printf '%s\n' "$*" >> "$ALERT_CALL_LOG"
exit "${MOCK_CURL_EXIT:-0}"
MOCK
cat > "$TMP/bin/restic" <<'MOCK'
#!/usr/bin/env bash
if [[ "$1" == snapshots ]]; then
  printf '[{"time":"%s"}]\n' "$MOCK_SNAPSHOT_TIME"
  exit 0
fi
exit 2
MOCK
chmod +x "$TMP/bin/curl" "$TMP/bin/restic"
export PATH="$TMP/bin:$PATH"
export ALERT_CALL_LOG="$TMP/curl.log"
export RESTIC_REPOSITORY=test RESTIC_PASSWORD_FILE="$TMP/password"
export ROUTING_BACKUP_ALERT_WEBHOOK_URL=https://alerts.example.test/hook
export ROUTING_BACKUP_STATE_DIR="$TMP/state"
export ROUTING_BACKUP_MAX_AGE_SECONDS=3600 ROUTING_BACKUP_STALE_REPEAT_SECONDS=86400
export MOCK_SNAPSHOT_TIME="$(date -u -d '2 hours ago' +%Y-%m-%dT%H:%M:%SZ)"

# Stale transition alerts once; repeated checks are deduplicated.
if bash "$SCRIPT_DIR/check-backup-freshness.sh"; then echo "Stale backup check unexpectedly passed." >&2; exit 1; fi
grep -q -- '--data-binary' "$ALERT_CALL_LOG"
first_count="$(wc -l < "$ALERT_CALL_LOG")"
if bash "$SCRIPT_DIR/check-backup-freshness.sh"; then echo "Stale backup check unexpectedly passed." >&2; exit 1; fi
[[ "$(wc -l < "$ALERT_CALL_LOG")" -eq "$first_count" ]]

# A fresh snapshot after a stale period emits a recovery notification.
export MOCK_SNAPSHOT_TIME="$(date -u +%Y-%m-%dT%H:%M:%SZ)"
bash "$SCRIPT_DIR/check-backup-freshness.sh"
[[ "$(wc -l < "$ALERT_CALL_LOG")" -eq $((first_count + 1)) ]]

# Failed and recovered backup jobs produce failure and success events.
cat > "$TMP/fake-backup.sh" <<'MOCK'
#!/usr/bin/env bash
exit "${MOCK_BACKUP_EXIT:-0}"
MOCK
chmod +x "$TMP/fake-backup.sh"
export ROUTING_BACKUP_SCRIPT_OVERRIDE="$TMP/fake-backup.sh"
export MOCK_BACKUP_EXIT=1
if bash "$SCRIPT_DIR/run-backup-job.sh" backup; then echo "Failed backup wrapper unexpectedly passed." >&2; exit 1; fi
grep -q '^failed$' "$TMP/state/backup-status"
export MOCK_BACKUP_EXIT=0
bash "$SCRIPT_DIR/run-backup-job.sh" backup
grep -q '^healthy$' "$TMP/state/backup-status"
[[ "$(wc -l < "$ALERT_CALL_LOG")" -eq $((first_count + 3)) ]]
echo "Routing backup alert tests passed."
