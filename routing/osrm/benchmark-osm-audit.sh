#!/usr/bin/env bash
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
if [[ "$#" -lt 2 ]]; then
  echo "Usage: $0 OUTPUT_DIR LABEL=INPUT.osm.pbf [LABEL=INPUT.osm.pbf ...]" >&2
  exit 2
fi

OUTPUT_DIR="$1"
shift
mkdir -p "$OUTPUT_DIR"
OUTPUT_DIR="$(cd "$OUTPUT_DIR" && pwd)"
SUMMARY="$OUTPUT_DIR/benchmark-summary.json"
TMP_SUMMARY="$SUMMARY.tmp"
REPORTS=()

for item in "$@"; do
  [[ "$item" == *=* ]] || { echo "Invalid input '$item'; expected LABEL=PATH." >&2; exit 2; }
  label="${item%%=*}"
  input="${item#*=}"
  [[ "$label" =~ ^[A-Za-z0-9._-]+$ ]] || { echo "Invalid benchmark label: $label" >&2; exit 2; }
  [[ -f "$input" && ! -L "$input" ]] || { echo "Input must be an existing regular PBF file, not a symlink: $input" >&2; exit 2; }
  report="$OUTPUT_DIR/$label.json"
  [[ ! -e "$report" ]] || { echo "Refusing to overwrite existing report: $report" >&2; exit 2; }
  echo "Benchmarking $label ($(du -h "$input" | awk '{print $1}'))…"
  python3 "$ROOT/audit-osm-connectivity.py" "$input" "$report"
  REPORTS+=("$report")
done

python3 - "$OUTPUT_DIR" "${REPORTS[@]}" <<'PY'
import json, os, sys
out_dir, *paths = sys.argv[1:]
runs = []
for path in paths:
    with open(path, encoding="utf-8") as stream:
        report = json.load(stream)
    perf = report.get("performance", {})
    runs.append({
        "label": os.path.basename(path)[:-5],
        "sourceFile": report.get("sourceFile"),
        "roadWayCount": report.get("scope", {}).get("roadWayCount"),
        "componentCount": report.get("componentAnalysis", {}).get("componentCount"),
        "inputPbfBytes": perf.get("inputPbfBytes"),
        "sqliteDatabaseBytes": perf.get("sqliteDatabaseBytes"),
        "pbfReadAndIndexSeconds": perf.get("pbfReadAndIndexSeconds"),
        "topologyAnalysisSeconds": perf.get("topologyAnalysisSeconds"),
        "totalSeconds": perf.get("totalSeconds"),
        "peakProcessRssBytes": perf.get("peakProcessRssBytes")
    })
summary = {
    "schemaVersion": 1,
    "status": "completed",
    "runsSequentially": True,
    "measurementWarning": "Results are host- and workload-specific single runs, not guarantees. Compare runs made on the same host under similar load.",
    "runs": runs
}
tmp = os.path.join(out_dir, "benchmark-summary.json.tmp")
with open(tmp, "w", encoding="utf-8") as stream:
    json.dump(summary, stream, indent=2, sort_keys=True)
    stream.write("\n")
os.replace(tmp, os.path.join(out_dir, "benchmark-summary.json"))
print("Benchmark summary: " + os.path.join(out_dir, "benchmark-summary.json"))
PY
