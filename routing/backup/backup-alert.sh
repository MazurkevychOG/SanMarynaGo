#!/usr/bin/env bash
set -euo pipefail
EVENT="${1:-unknown}"
DETAIL="${2:-No additional details.}"
WEBHOOK="${ROUTING_BACKUP_ALERT_WEBHOOK_URL:-}"
TOKEN="${ROUTING_BACKUP_ALERT_BEARER_TOKEN:-}"
case "$EVENT" in backup_succeeded|backup_failed|restore_verification_succeeded|restore_verification_failed|backup_stale|backup_fresh) ;; *) echo "Unknown routing backup alert event: $EVENT" >&2; exit 2 ;; esac
if [[ -z "$WEBHOOK" ]]; then
  echo "ALERT $EVENT: $DETAIL (webhook not configured; event remains in systemd journal)."
  exit 0
fi
for command in curl jq; do command -v "$command" >/dev/null 2>&1 || { echo "Missing required command: $command" >&2; exit 2; }; done
payload="$(jq -cn --arg event "$EVENT" --arg detail "$DETAIL" --arg timestamp "$(date -Is)" '{source:"SanMarynaGO routing backups",event:$event,detail:$detail,timestamp:$timestamp}')"
args=(-fsS --connect-timeout 5 --max-time 15 -X POST -H "Content-Type: application/json" --data-binary "$payload")
[[ -z "$TOKEN" ]] || args+=(-H "Authorization: Bearer $TOKEN")
curl "${args[@]}" "$WEBHOOK" >/dev/null
echo "ALERT-SENT $EVENT"
