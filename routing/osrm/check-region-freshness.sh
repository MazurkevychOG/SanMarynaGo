#!/usr/bin/env bash
set -euo pipefail
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REGISTRY="${ROUTING_REGISTRY_PATH:-$ROOT/../gateway/config/regions.json}"
DATA_DIR="${OSRM_DATA_DIR:-$ROOT/data}"
MAX_AGE_DAYS="${OSRM_MAX_DATA_AGE_DAYS:-45}"
JSON_OUTPUT=false
usage(){ echo "Usage: check-region-freshness.sh [--max-age-days N] [--json]" >&2; exit 2; }
while [[ $# -gt 0 ]]; do
  case "$1" in
    --max-age-days) [[ $# -ge 2 && "$2" =~ ^[1-9][0-9]*$ ]] || usage; MAX_AGE_DAYS="$2"; shift 2 ;;
    --json) JSON_OUTPUT=true; shift ;;
    *) usage ;;
  esac
done
[[ "$MAX_AGE_DAYS" =~ ^[1-9][0-9]*$ ]] || usage
for command in jq date find; do command -v "$command" >/dev/null 2>&1 || { echo "Missing required command: $command" >&2; exit 2; }; done
[[ -s "$REGISTRY" && ! -L "$REGISTRY" ]] || { echo "Missing, empty or symlinked active registry: $REGISTRY" >&2; exit 2; }
jq -e '.regions | type == "array"' "$REGISTRY" >/dev/null || { echo "Invalid active registry." >&2; exit 2; }
NOW="$(date +%s)"
CUTOFF="$((NOW - MAX_AGE_DAYS * 86400))"
RESULTS=()
OVERALL=0
mapfile -t BACKENDS < <(jq -r '[ (.regions[]? | select(.enabled != false)), (if (.crossRegion | type) == "object" and .crossRegion.enabled != false then .crossRegion else empty end) ][] | [.id // "", .dataRegionPath // "", .graphVersion // "", .osmDataTimestamp // ""] | @tsv' "$REGISTRY")
for backend in "${BACKENDS[@]}"; do
  IFS=$'\t' read -r id region_path graph_version timestamp <<< "$backend"
  status="unknown"; age_days=""; detail=""
  if [[ ! "$id" =~ ^[a-z0-9][a-z0-9-]{1,62}$ || ! "$region_path" =~ ^[A-Za-z0-9_/-]+$ || "$region_path" == /* || "$region_path" == *".."* || ! "$graph_version" =~ ^[A-Za-z0-9][A-Za-z0-9._-]*$ ]]; then
    detail="Missing or unsafe backend metadata"; OVERALL=2
  else
    dataset="${region_path##*/}"
    dataset_dir="$DATA_DIR/versions/$dataset"
    manifest=""
    if [[ -d "$dataset_dir" && ! -L "$dataset_dir" ]]; then
      while IFS= read -r candidate; do
        [[ ! -L "$candidate" ]] || continue
        if jq -e --arg graph "$graph_version" --arg timestamp "$timestamp" '.graphVersion == $graph and .coverageStatus == "validated" and .osmDataTimestamp == $timestamp' "$candidate" >/dev/null 2>&1; then manifest="$candidate"; break; fi
      done < <(find "$dataset_dir" -mindepth 2 -maxdepth 2 -type f -name manifest.json -print 2>/dev/null)
    fi
    if [[ -z "$manifest" ]]; then
      status="missing-manifest"; detail="Validated active graph manifest or matching source timestamp not found"; OVERALL=2
    elif [[ -z "$timestamp" || "$timestamp" == "null" ]]; then
      status="unknown"; detail="OSM source timestamp is missing"; OVERALL=2
    else
      source_epoch="$(date -u -d "$timestamp" +%s 2>/dev/null || true)"
      if [[ ! "$source_epoch" =~ ^[0-9]+$ ]]; then
        status="unknown"; detail="OSM source timestamp is invalid"; OVERALL=2
      else
        age_days="$(((NOW - source_epoch) / 86400))"
        if (( source_epoch > NOW + 86400 )); then
          status="unknown"; detail="OSM source timestamp is in the future"; OVERALL=2
        elif (( source_epoch < CUTOFF )); then
          status="stale"; detail="OSM source data exceeds the configured freshness window"; (( OVERALL < 1 )) && OVERALL=1
        else
          status="fresh"; detail="Active graph source data is within the freshness window"
        fi
      fi
    fi
  fi
  if [[ "$JSON_OUTPUT" == true ]]; then
    RESULTS+=("$(jq -cn --arg id "$id" --arg status "$status" --arg ageDays "$age_days" --arg detail "$detail" '{id:$id,status:$status,ageDays:($ageDays|if .=="" then null else tonumber end),detail:$detail}')")
  else
    printf '%-24s %-16s age=%-5s %s\n' "$id" "$status" "${age_days:--}" "$detail"
  fi
done
if [[ "$JSON_OUTPUT" == true ]]; then
  printf '{"maxAgeDays":%s,"checkedAt":"%s","backends":[%s]}\n' "$MAX_AGE_DAYS" "$(date -u +%Y-%m-%dT%H:%M:%SZ)" "$(IFS=,; echo "${RESULTS[*]}")"
fi
exit "$OVERALL"
