#!/usr/bin/env bash
set -euo pipefail
# Backward-compatible first-region shortcut. New deployments should use build-region.sh.
export OSM_REGION_PATH="${OSM_REGION_PATH:-europe/albania}"
export OSM_DATASET_NAME="${OSM_DATASET_NAME:-albania}"
exec "$(dirname "$0")/build-region.sh"
