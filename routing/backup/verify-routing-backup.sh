#!/usr/bin/env bash
set -euo pipefail
APP_DIR="${SANMARYNAGO_APP_DIR:-/opt/sanmarynago}"
REGISTRY_PATH="${ROUTING_REGISTRY_PATH:-$APP_DIR/routing/gateway/config/regions.json}"
OSRM_DATA_DIR="${OSRM_DATA_DIR:-$APP_DIR/routing/osrm/data}"
RESTIC_TAG="${RESTIC_BACKUP_TAG:-sanmarynago-routing}"
RESTORE_ROOT="${OSRM_BACKUP_RESTORE_ROOT:-}"
CLEANUP_RESTORE="${OSRM_BACKUP_KEEP_RESTORE:-false}"
die() { echo "ERROR: $*" >&2; exit 2; }
for command in restic jq node find docker; do command -v "$command" >/dev/null 2>&1 || die "Missing required command: $command"; done
[[ -n "${RESTIC_REPOSITORY:-}" ]] || die "RESTIC_REPOSITORY is not configured."
[[ -n "${RESTIC_PASSWORD_FILE:-}" && -r "$RESTIC_PASSWORD_FILE" ]] || die "RESTIC_PASSWORD_FILE must point to a readable password file."
[[ -f "$APP_DIR/routing/osrm/verify-built-graph.sh" && -f "$APP_DIR/routing/osrm/verify-osrm-image.sh" ]] || die "OSRM graph/image verification helpers are missing from the deployment."
if [[ "${OSRM_BACKUP_RUNTIME_TEST:-false}" == true ]]; then
  [[ -f "$APP_DIR/routing/backup/verify-restored-osrm-runtime.sh" && -f "$APP_DIR/routing/osrm/validate-coverage-suite.mjs" ]] || die "Restored OSRM runtime test helper is missing."
fi
if [[ -n "$RESTORE_ROOT" ]]; then
  [[ ! -e "$RESTORE_ROOT" ]] || die "Restore target already exists: $RESTORE_ROOT"
  mkdir -p "$RESTORE_ROOT"
else
  RESTORE_ROOT="$(mktemp -d /tmp/sanmarynago-restore-check.XXXXXX)"
fi
cleanup() { if [[ "$CLEANUP_RESTORE" != true ]]; then rm -rf -- "$RESTORE_ROOT"; else echo "Restored verification files retained at $RESTORE_ROOT"; fi; }
trap cleanup EXIT
snapshots="$(restic snapshots --json --latest 1 --tag "$RESTIC_TAG")"
echo "$snapshots" | jq -e 'type == "array" and length > 0 and .[0].id' >/dev/null || die "No tagged routing backup snapshot is available."
restic restore latest --target "$RESTORE_ROOT" --tag "$RESTIC_TAG" --include "$REGISTRY_PATH"
RESTORED_REGISTRY="$RESTORE_ROOT$REGISTRY_PATH"
[[ -s "$RESTORED_REGISTRY" ]] || die "Restored routing registry is missing."
node "$APP_DIR/routing/gateway/validate-registry.mjs" "$RESTORED_REGISTRY" >/dev/null || die "Restored registry validation failed."
while IFS= read -r graph; do
  [[ -n "$graph" ]] || continue
  [[ "$graph" =~ ^[A-Za-z0-9._-]+$ ]] || die "Unsafe graphVersion in restored registry: $graph"
  graph_path="$(find "$OSRM_DATA_DIR/versions" -mindepth 3 -maxdepth 3 -type f -name "$graph.osrm" -print -quit 2>/dev/null || true)"
  [[ -n "$graph_path" ]] || die "No source graph directory found for active graph '$graph'."
  graph_dir="$(dirname "$graph_path")"
  restic restore latest --target "$RESTORE_ROOT" --tag "$RESTIC_TAG" --include "$graph_dir"
  restored_graph_dir="$RESTORE_ROOT$graph_dir"
  restored_graph="$restored_graph_dir/$graph.osrm"
  [[ -s "$restored_graph" ]] || die "Restored active graph file is missing: $graph"
  manifest="$restored_graph_dir/manifest.json"
  [[ -s "$manifest" ]] && jq -e --arg graph "$graph" '.graphVersion == $graph' "$manifest" >/dev/null || die "Restored graph manifest is missing or mismatched: $graph"
  echo "Checking restored graph component inventory and SHA-256: $graph"
  bash "$APP_DIR/routing/osrm/verify-built-graph.sh" "$manifest" "$restored_graph_dir" || die "Restored graph integrity verification failed: $graph"
  echo "Checking exact OSRM runtime image identity: $graph"
  bash "$APP_DIR/routing/osrm/verify-osrm-image.sh" "$manifest" >/dev/null || die "Restored graph OSRM image compatibility verification failed: $graph"
  echo "RESTORE-OK graph=$graph (files, SHA-256 and OSRM image verified)"
  if [[ "${OSRM_BACKUP_RUNTIME_TEST:-false}" == true ]]; then
    bash "$APP_DIR/routing/backup/verify-restored-osrm-runtime.sh" "$manifest" "$restored_graph_dir" || die "Restored OSRM runtime verification failed: $graph"
  fi
done < <(jq -r '[.regions[]? | select(.enabled != false) | .graphVersion // empty] + (if (.crossRegion | type) == "object" and .crossRegion.enabled != false then [.crossRegion.graphVersion // empty] else [] end) | unique | .[]' "$RESTORED_REGISTRY")
restic check
if [[ "${OSRM_BACKUP_RUNTIME_TEST:-false}" == true ]]; then
  echo "RESTORE-VERIFIED: registry, active graph bytes, OSRM image, temporary runtime containers, representative routes and Restic repository integrity passed."
else
  echo "RESTORE-VERIFIED: latest registry and every active OSRM graph were restored; component SHA-256, image identity and Restic repository integrity passed."
fi
