#!/usr/bin/env bash
set -euo pipefail

# Safe retention for immutable OSRM graph versions. Dry-run is the default.
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
GATEWAY_DIR="${OSRM_GATEWAY_DIR:-$(cd "$ROOT/../gateway" && pwd)}"
DATA_DIR="${OSRM_DATA_DIR:-$ROOT/data}"
usage() {
  echo "Usage: manage-region-versions.sh DATASET [--keep N] [--min-free-gib N] [--apply]" >&2
  echo "Dry-run is the default; --apply is required to delete files. --min-free-gib prunes eligible old versions only until the free-space target is met." >&2
  exit 2
}
[[ $# -ge 1 ]] || usage
DATASET="$1"; shift
[[ "$DATASET" =~ ^[A-Za-z0-9_-]+$ ]] || usage
KEEP="${OSRM_KEEP_VERSIONS:-3}"
MIN_FREE_GIB=0
APPLY=false
while [[ $# -gt 0 ]]; do
  case "$1" in
    --apply) APPLY=true; shift ;;
    --keep) [[ $# -ge 2 && "$2" =~ ^[1-9][0-9]*$ ]] || usage; KEEP="$2"; shift 2 ;;
    --min-free-gib) [[ $# -ge 2 && "$2" =~ ^[1-9][0-9]*$ ]] || usage; MIN_FREE_GIB="$2"; shift 2 ;;
    *) usage ;;
  esac
done
[[ "$KEEP" =~ ^[1-9][0-9]*$ ]] || usage
VERSION_ROOT="$DATA_DIR/versions/$DATASET"
[[ -d "$VERSION_ROOT" ]] || { echo "No version directory: $VERSION_ROOT"; exit 0; }
for command in docker jq flock realpath df; do
  command -v "$command" >/dev/null 2>&1 || { echo "Missing required command: $command" >&2; exit 2; }
done

# Share a lock with build and candidate deployment to prevent delete/use races.
mkdir -p "$DATA_DIR/.locks"
exec 9>"$DATA_DIR/.locks/$DATASET.lock"
flock -n 9 || { echo "Another build/deploy/retention operation is active for $DATASET." >&2; exit 2; }

declare -A protected=()
declare -A reason=()
count=0
while IFS= read -r line; do
  [[ -n "$line" ]] || continue
  candidate_dir="$VERSION_ROOT/$line"
  candidate_manifest="$candidate_dir/manifest.json"
  # Incomplete folders do not consume the completed-version retention quota.
  [[ ! -L "$candidate_dir" && ! -L "$candidate_manifest" && -s "$candidate_manifest" ]] || continue
  candidate_graph="$(jq -r '.graphVersion // empty' "$candidate_manifest" 2>/dev/null || true)"
  [[ "$candidate_graph" =~ ^[A-Za-z0-9][A-Za-z0-9._-]*$ && "$candidate_graph" != "." && "$candidate_graph" != ".." ]] || continue
  candidate_graph_file="$candidate_dir/$candidate_graph.osrm"
  [[ ! -L "$candidate_graph_file" && -s "$candidate_graph_file" ]] || continue
  count=$((count + 1))
  if (( count <= KEEP )); then
    protected["$line"]=1
    reason["$line"]="within newest $KEEP completed versions"
  fi
done < <(find "$VERSION_ROOT" -mindepth 1 -maxdepth 1 -type d -printf '%T@ %f\n' | sort -nr | awk '{print $2}')

# Protect graph versions referenced by the live registry or staged candidate files.
for registry in "$GATEWAY_DIR/config/regions.json" "$GATEWAY_DIR"/candidate-*.json; do
  [[ -f "$registry" ]] || continue
  while IFS= read -r graph; do
    [[ -n "$graph" ]] && protected["graph:$graph"]=1
  done < <(jq -r '.. | objects | .graphVersion? // empty' "$registry" 2>/dev/null || true)
done

# Protect every graph directory mounted by any Docker container (running or stopped).
while IFS= read -r container; do
  [[ -n "$container" ]] || continue
  while IFS= read -r source; do
    [[ -n "$source" ]] || continue
    source="$(realpath -m "$source")"
    case "$source" in
      "$VERSION_ROOT"/*)
        relative="${source#"$VERSION_ROOT/"}"
        version="${relative%%/*}"
        protected["$version"]=1
        reason["$version"]="mounted by Docker container $container"
        ;;
    esac
  done < <(docker inspect --format '{{range .Mounts}}{{println .Source}}{{end}}' "$container" 2>/dev/null || true)
done < <(docker ps -aq)

echo "Dataset: $DATASET"
echo "Retention: newest $KEEP complete versions, plus every referenced or mounted graph"
if (( MIN_FREE_GIB > 0 )); then echo "Free-space target: ${MIN_FREE_GIB} GiB"; fi
df -h "$DATA_DIR" | tail -n 1 | awk '{print "Disk: "$4" available of "$2" ("$5" used)"}'
echo "Mode: $([[ "$APPLY" == true ]] && echo APPLY || echo DRY-RUN)"
removed=0
skipped=0
planned_reclaim_bytes=0
target_bytes=$((MIN_FREE_GIB * 1073741824))
while IFS= read -r version_dir; do
  [[ -d "$version_dir" ]] || continue
  version="${version_dir##*/}"
  manifest="$version_dir/manifest.json"
  # Never follow symlinks or trust manifest-controlled paths during retention.
  if [[ -L "$version_dir" || -L "$manifest" || ! -s "$manifest" ]] ||
     ! jq -e '.graphVersion and (.graphVersion | type == "string")' "$manifest" >/dev/null 2>&1; then
    echo "KEEP $version (no safe, valid completed manifest)"
    skipped=$((skipped + 1))
    continue
  fi
  graph="$(jq -r '.graphVersion' "$manifest")"
  if [[ ! "$graph" =~ ^[A-Za-z0-9][A-Za-z0-9._-]*$ || "$graph" == "." || "$graph" == ".." ]]; then
    echo "KEEP $version (unsafe graphVersion in manifest)"
    skipped=$((skipped + 1))
    continue
  fi
  graph_file="$version_dir/$graph.osrm"
  if [[ -L "$graph_file" || ! -s "$graph_file" ]]; then
    echo "KEEP $version (graph file is missing or a symlink; retain for diagnosis)"
    skipped=$((skipped + 1))
    continue
  fi
  if [[ -n "${protected[$version]+x}" || -n "${protected[graph:$graph]+x}" ]]; then
    echo "KEEP $version (${reason[$version]:-referenced by active registry or candidate})"
    skipped=$((skipped + 1))
    continue
  fi
  if (( MIN_FREE_GIB > 0 )); then
    available_kib="$(df -Pk "$DATA_DIR" | tail -n 1 | awk '{print $4}')"
    available_bytes=$((available_kib * 1024))
    (( available_bytes + planned_reclaim_bytes >= target_bytes )) && { echo "STOP: free-space target reached; leaving remaining versions untouched."; break; }
  fi
  resolved="$(realpath -m "$version_dir")"
  [[ "$resolved" == "$VERSION_ROOT/"* && ! -L "$version_dir" ]] || {
    echo "KEEP $version (path safety check failed)"
    skipped=$((skipped + 1)); continue;
  }
  candidate_bytes="$(du -sb -- "$resolved" | awk '{print $1}')"
  if [[ "$APPLY" == true ]]; then
    rm -rf --one-file-system -- "$resolved"
    echo "REMOVED $version (${candidate_bytes} bytes)"
    removed=$((removed + 1))
  else
    echo "WOULD REMOVE $version (${candidate_bytes} bytes)"
    removed=$((removed + 1))
    planned_reclaim_bytes=$((planned_reclaim_bytes + candidate_bytes))
  fi
done < <(find "$VERSION_ROOT" -mindepth 1 -maxdepth 1 -type d -printf '%T@ %p\n' | sort -nr | cut -d' ' -f2-)

echo "Summary: $removed candidate(s) listed; $skipped protected/incomplete version(s)."
if (( MIN_FREE_GIB > 0 )); then
  final_available_kib="$(df -Pk "$DATA_DIR" | tail -n 1 | awk '{print $4}')"
  final_available_bytes=$((final_available_kib * 1024))
  if [[ "$APPLY" == true ]]; then echo "Free space after cleanup: $((final_available_bytes/1073741824)) GiB"; else echo "Estimated free space after listed cleanup: $(((final_available_bytes+planned_reclaim_bytes)/1073741824)) GiB"; fi
fi
if [[ "$APPLY" != true ]]; then
  echo "No files were deleted. Re-run with --apply to perform the listed cleanup."
fi
