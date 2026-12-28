#!/usr/bin/env bash
set -euo pipefail
APP_DIR="${SANMARYNAGO_APP_DIR:-/opt/sanmarynago}"
REGISTRY_PATH="${ROUTING_REGISTRY_PATH:-$APP_DIR/routing/gateway/config/regions.json}"
OSRM_DATA_DIR="${OSRM_DATA_DIR:-$APP_DIR/routing/osrm/data}"
RESTIC_TAG="${RESTIC_BACKUP_TAG:-sanmarynago-routing}"
CONFIG_FILES=(/etc/caddy/Caddyfile /etc/caddy/sanmarynago/osrm /etc/sanmaryna/routing.env /etc/sanmaryna/road-enrichment.env /etc/sanmarynago/osrm-monitor.env)
die() { echo "ERROR: $*" >&2; exit 2; }
for command in restic jq node find; do command -v "$command" >/dev/null 2>&1 || die "Missing required command: $command"; done
[[ -n "${RESTIC_REPOSITORY:-}" ]] || die "RESTIC_REPOSITORY is not configured."
[[ -n "${RESTIC_PASSWORD_FILE:-}" && -r "$RESTIC_PASSWORD_FILE" ]] || die "RESTIC_PASSWORD_FILE must point to a readable password file."
[[ -s "$REGISTRY_PATH" ]] || die "Routing registry not found: $REGISTRY_PATH"
[[ -d "$OSRM_DATA_DIR/versions" ]] || die "OSRM version directory not found: $OSRM_DATA_DIR/versions"
node "$APP_DIR/routing/gateway/validate-registry.mjs" "$REGISTRY_PATH" >/dev/null || die "Routing registry validation failed."
BACKUP_PATHS=("$REGISTRY_PATH")
GRAPH_COUNT=0
while IFS= read -r -d '' manifest; do
  graph="$(jq -r '.graphVersion // empty' "$manifest" 2>/dev/null || true)"
  [[ "$graph" =~ ^[A-Za-z0-9._-]+$ ]] || continue
  graph_dir="$(dirname "$manifest")"
  [[ -s "$graph_dir/$graph.osrm" ]] || continue
  BACKUP_PATHS+=("$graph_dir")
  GRAPH_COUNT=$((GRAPH_COUNT + 1))
done < <(find "$OSRM_DATA_DIR/versions" -mindepth 3 -maxdepth 3 -type f -name manifest.json -print0)
while IFS= read -r graph; do
  [[ -n "$graph" ]] || continue
  [[ "$graph" =~ ^[A-Za-z0-9._-]+$ ]] || die "Unsafe graphVersion in registry: $graph"
  found=false
  for path in "${BACKUP_PATHS[@]:1}"; do
    if [[ -s "$path/$graph.osrm" ]]; then found=true; break; fi
  done
  [[ "$found" == true ]] || die "Active graph '$graph' is missing from completed OSRM versions; refusing to report a complete backup."
done < <(jq -r '[.regions[]? | select(.enabled != false) | .graphVersion // empty] + (if (.crossRegion | type) == "object" and .crossRegion.enabled != false then [.crossRegion.graphVersion // empty] else [] end) | .[]' "$REGISTRY_PATH")
for path in "${CONFIG_FILES[@]}"; do [[ -e "$path" ]] && BACKUP_PATHS+=("$path"); done
export RESTIC_CACHE_DIR="${RESTIC_CACHE_DIR:-/var/cache/restic/sanmarynago}"
echo "Creating encrypted SanMarynaGO routing backup."
echo "Repository: configured (credentials are not displayed)"
echo "Completed graph directories: $GRAPH_COUNT"
restic backup --host "$(hostname -f 2>/dev/null || hostname)" --tag "$RESTIC_TAG" --exclude '*.osm.pbf' --exclude '*.md5' --exclude '.locks' "${BACKUP_PATHS[@]}"
snapshot_json="$(restic snapshots --json --latest 1 --tag "$RESTIC_TAG")"
echo "$snapshot_json" | jq -e 'type == "array" and length > 0 and .[0].id' >/dev/null || die "Restic did not report a completed backup snapshot."
restic forget --tag "$RESTIC_TAG" --keep-daily 7 --keep-weekly 4 --keep-monthly 6 --prune
echo "Backup completed and retention applied."
