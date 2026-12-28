#!/usr/bin/env bash
set -euo pipefail

# Daily disk/inode monitoring and a conservative linear free-space forecast.
OSRM_DATA_DIR="${OSRM_DATA_DIR:-/opt/sanmarynago/routing/osrm/data}"
ROUTING_BACKUP_MOUNT="${ROUTING_BACKUP_MOUNT:-}"
STATE_DIR="${STORAGE_MONITOR_STATE_DIR:-/var/lib/sanmarynago-storage-monitor}"
WARNING_FREE_PERCENT="${STORAGE_WARNING_FREE_PERCENT:-20}"
CRITICAL_FREE_PERCENT="${STORAGE_CRITICAL_FREE_PERCENT:-10}"
MIN_FREE_GIB="${STORAGE_MIN_FREE_GIB:-20}"
FORECAST_DAYS="${STORAGE_FORECAST_DAYS:-14}"
HISTORY_DAYS="${STORAGE_HISTORY_DAYS:-30}"
REPEAT_SECONDS="${STORAGE_ALERT_REPEAT_SECONDS:-86400}"
WEBHOOK_URL="${ROUTING_BACKUP_ALERT_WEBHOOK_URL:-}"
WEBHOOK_TOKEN="${ROUTING_BACKUP_ALERT_BEARER_TOKEN:-}"
NOW="${STORAGE_NOW_EPOCH:-$(date +%s)}"
ALERT_SCRIPT="${STORAGE_ALERT_SCRIPT:-}"

log(){ printf '%s\n' "$*"; }
die(){ log "ERROR: $*" >&2; exit 1; }
for n in "$WARNING_FREE_PERCENT" "$CRITICAL_FREE_PERCENT" "$MIN_FREE_GIB" "$FORECAST_DAYS" "$HISTORY_DAYS" "$REPEAT_SECONDS"; do
  [[ "$n" =~ ^[0-9]+$ ]] || die "Storage thresholds must be non-negative integers."
done
(( CRITICAL_FREE_PERCENT < WARNING_FREE_PERCENT && WARNING_FREE_PERCENT <= 100 )) || die "Require critical percent < warning percent <= 100."
[[ -d "$OSRM_DATA_DIR" ]] || die "OSRM data directory does not exist: $OSRM_DATA_DIR"
mkdir -p "$STATE_DIR"
chmod 0700 "$STATE_DIR"
exec 9>"$STATE_DIR/monitor.lock"
flock -n 9 || { log "Another storage monitor is already running."; exit 0; }

read_fs(){
  local path="$1" row
  row="$(df -Pk -- "$path" | tail -n 1)"
  read -r FS BLOCKS USED AVAILABLE USEP MOUNT <<<"$row"
  [[ "$AVAILABLE" =~ ^[0-9]+$ && "$USEP" =~ ^[0-9]+%$ ]] || die "Cannot parse filesystem capacity for $path."
  local inode_row inode_available inode_use
  inode_row="$(df -Pi -- "$path" | tail -n 1)"
  read -r _ _ _ inode_available inode_use _ <<<"$inode_row"
  [[ "$inode_available" =~ ^[0-9]+$ && "$inode_use" =~ ^[0-9]+%$ ]] || die "Cannot parse inode capacity for $path."
  local used_percent inode_used_percent
  used_percent="${USEP%\%}"
  inode_used_percent="${inode_use%\%}"
  printf '%s|%s|%s|%s|%s|%s|%s\n' "$FS" "$MOUNT" "$((AVAILABLE*1024))" "$((100-used_percent))" "$inode_available" "$((100-inode_used_percent))" "$path"
}
send_alert(){
  local event="$1" detail="$2"
  if [[ -n "$ALERT_SCRIPT" && -x "$ALERT_SCRIPT" ]]; then
    "$ALERT_SCRIPT" "$event" "$detail" || log "WARNING: alert delivery failed for $event"
  elif [[ -n "$WEBHOOK_URL" ]]; then
    local payload
    payload="$(jq -cn --arg source "sanmarynago-storage-monitor" --arg event "$event" --arg detail "$detail" --arg timestamp "$(date -u -d "@$NOW" +%FT%TZ)" '{source:$source,event:$event,detail:$detail,timestamp:$timestamp}')"
    if [[ -n "$WEBHOOK_TOKEN" ]]; then
      curl -fsS --max-time 10 -H "Content-Type: application/json" -H "Authorization: Bearer $WEBHOOK_TOKEN" -d "$payload" "$WEBHOOK_URL" >/dev/null || log "WARNING: storage alert webhook failed"
    else
      curl -fsS --max-time 10 -H "Content-Type: application/json" -d "$payload" "$WEBHOOK_URL" >/dev/null || log "WARNING: storage alert webhook failed"
    fi
  else
    log "ADMIN ALERT (no webhook configured): $event — $detail"
  fi
}
transition_alert(){
  local key="$1" status="$2" event="$3" detail="$4"
  local file="$STATE_DIR/$key.state" last="$STATE_DIR/$key.last-alert" previous
  previous="$(cat "$file" 2>/dev/null || true)"
  if [[ -z "$previous" ]]; then
    printf '%s\n' "$status" > "$file"
    if [[ "$status" != "healthy" ]]; then send_alert "$event" "$detail"; printf '%s\n' "$NOW" > "$last"; fi
  elif [[ "$status" != "$previous" ]]; then
    printf '%s\n' "$status" > "$file"
    if [[ "$status" == "healthy" ]]; then send_alert "${key}_recovered" "$detail"; else send_alert "$event" "$detail"; fi
    printf '%s\n' "$NOW" > "$last"
  elif [[ "$status" != "healthy" ]]; then
    local last_time; last_time="$(cat "$last" 2>/dev/null || echo 0)"
    if (( NOW - last_time >= REPEAT_SECONDS )); then send_alert "$event" "$detail"; printf '%s\n' "$NOW" > "$last"; fi
  fi
}
sample_graph_bytes="$(du -sb "$OSRM_DATA_DIR" | awk '{print $1}')"
[[ "$sample_graph_bytes" =~ ^[0-9]+$ ]] || die "Cannot measure OSRM graph directory."
declare -A seen=()
paths=("$OSRM_DATA_DIR")
[[ -z "$ROUTING_BACKUP_MOUNT" ]] || paths+=("$ROUTING_BACKUP_MOUNT")
for path in "${paths[@]}"; do
  [[ -e "$path" ]] || { log "WARNING: monitored path missing: $path"; continue; }
  IFS='|' read -r fs mount free_bytes free_pct inode_free inode_free_pct actual_path <<<"$(read_fs "$path")"
  [[ -n "${seen[$mount]:-}" ]] && continue
  seen[$mount]=1
  gib=$((free_bytes/1073741824))
  status=healthy
  (( free_pct >= WARNING_FREE_PERCENT && gib >= MIN_FREE_GIB && inode_free_pct >= WARNING_FREE_PERCENT )) || status=warning
  (( free_pct >= CRITICAL_FREE_PERCENT && gib >= MIN_FREE_GIB && inode_free_pct >= CRITICAL_FREE_PERCENT )) || status=critical
  detail="Mount $mount: free ${free_pct}% (${gib} GiB), free inodes ${inode_free_pct}%; OSRM data ${sample_graph_bytes} bytes."
  log "$detail"
  transition_alert "storage_$(printf '%s' "$mount" | tr -cs 'A-Za-z0-9' '_')" "$status" "storage_$status" "$detail"

  # One daily sample per filesystem; keep a bounded history for a rough trend.
  hist="$STATE_DIR/$(printf '%s' "$mount" | tr -cs 'A-Za-z0-9' '_').history"
  day="$(date -u -d "@$NOW" +%F)"
  tmp="$hist.tmp"
  { grep -v "^$day " "$hist" 2>/dev/null || true; printf '%s %s %s\n' "$day" "$NOW" "$free_bytes"; } | sort -k2,2n > "$tmp"
  tail -n "$HISTORY_DAYS" "$tmp" > "$hist"
  rm -f "$tmp"
  first="$(head -n 1 "$hist" 2>/dev/null || true)"
  if [[ -n "$first" ]]; then
    read -r first_day first_epoch first_free <<<"$first"
    elapsed=$((NOW-first_epoch))
    if (( elapsed >= 86400 && free_bytes < first_free )); then
      growth_per_day=$(((first_free-free_bytes)*86400/elapsed))
      if (( growth_per_day > 0 )); then
        target=$((MIN_FREE_GIB*1073741824))
        (( target > free_bytes )) && days_left=0 || days_left=$(((free_bytes-target)/growth_per_day))
        if (( days_left <= FORECAST_DAYS )); then
          transition_alert "storage_forecast_$(printf '%s' "$mount" | tr -cs 'A-Za-z0-9' '_')" "warning" "storage_forecast_warning" "At current observed free-space decline (${growth_per_day} bytes/day), $mount may reach ${MIN_FREE_GIB} GiB free in about ${days_left} days. Forecast uses observed samples and is approximate."
        else
          transition_alert "storage_forecast_$(printf '%s' "$mount" | tr -cs 'A-Za-z0-9' '_')" "healthy" "storage_forecast_warning" "Disk-space forecast for $mount is outside the ${FORECAST_DAYS}-day warning window."
        fi
      else
        transition_alert "storage_forecast_$(printf '%s' "$mount" | tr -cs 'A-Za-z0-9' '_')" "healthy" "storage_forecast_warning" "No sustained free-space decline detected on $mount."
      fi
    else
      log "Forecast for $mount needs at least two samples separated by 24 hours."
    fi
  fi
done
