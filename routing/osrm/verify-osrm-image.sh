#!/usr/bin/env bash
set -euo pipefail
if [[ $# -ne 1 ]]; then echo "Usage: verify-osrm-image.sh MANIFEST_PATH" >&2; exit 2; fi
MANIFEST="$1"
[[ -f "$MANIFEST" && ! -L "$MANIFEST" ]] || { echo "Graph manifest must be a regular non-symlink file." >&2; exit 2; }
EXPECTED_ID="$(jq -er '.osrmImageId | select(type == "string" and test("^sha256:[a-f0-9]{64}$"))' "$MANIFEST")" || {
 echo "Manifest does not contain a valid immutable OSRM image ID; rebuild the graph." >&2; exit 2;
}
EXPECTED_TAG="$(jq -er '.osrmImage | select(type == "string" and length > 0)' "$MANIFEST")"
command -v docker >/dev/null 2>&1 || { echo "Docker is required to verify the OSRM image." >&2; exit 2; }
ACTUAL_ID="$(docker image inspect "$EXPECTED_TAG" --format '{{.Id}}' 2>/dev/null)" || {
 echo "The OSRM image recorded by this graph is not available locally: $EXPECTED_TAG" >&2; exit 2;
}
[[ "$ACTUAL_ID" == "$EXPECTED_ID" ]] || {
 echo "OSRM image mismatch: graph was built with $EXPECTED_ID but local tag resolves to $ACTUAL_ID." >&2
 exit 2
}
if [[ -n "$(jq -r '.osrmImageDigest // ""' "$MANIFEST")" ]]; then
 EXPECTED_DIGEST="$(jq -er '.osrmImageDigest' "$MANIFEST")"
 ACTUAL_DIGEST="$(docker image inspect "$EXPECTED_TAG" --format '{{range .RepoDigests}}{{println .}}{{end}}' 2>/dev/null | grep -Fxc "$EXPECTED_DIGEST" || true)"
 [[ "$ACTUAL_DIGEST" == "1" ]] || { echo "OSRM image repository digest does not match the graph manifest." >&2; exit 2; }
fi
printf '%s\n' "$EXPECTED_ID"
