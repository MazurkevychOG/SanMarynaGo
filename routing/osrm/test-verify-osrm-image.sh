#!/usr/bin/env bash
set -euo pipefail
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
TMP="$(mktemp -d)"; trap 'rm -rf "$TMP"' EXIT
mkdir -p "$TMP/bin"
cat > "$TMP/bin/docker" <<'MOCK'
#!/usr/bin/env bash
[[ "$1" == "image" && "$2" == "inspect" ]] || exit 9
if [[ "$4" == "--format" && "$5" == "{{.Id}}" ]]; then printf '%s\n' "${MOCK_IMAGE_ID:-sha256:aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa}"; exit 0; fi
if [[ "$4" == "--format" && "$5" == "{{range .RepoDigests}}{{println .}}{{end}}" ]]; then printf '%s\n' "${MOCK_IMAGE_DIGEST:-ghcr.io/project-osrm/osrm-backend@sha256:bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb}"; exit 0; fi
exit 8
MOCK
chmod +x "$TMP/bin/docker"
export PATH="$TMP/bin:$PATH"
ID="sha256:aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa"
DIGEST="ghcr.io/project-osrm/osrm-backend@sha256:bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb"
jq -n --arg id "$ID" --arg digest "$DIGEST" '{osrmImage:"ghcr.io/project-osrm/osrm-backend:latest",osrmImageId:$id,osrmImageDigest:$digest}' > "$TMP/manifest.json"
bash "$ROOT/verify-osrm-image.sh" "$TMP/manifest.json" >/dev/null
echo "PASS: exact image ID and digest accepted"
if MOCK_IMAGE_ID="sha256:cccccccccccccccccccccccccccccccccccccccccccccccccccccccccccccccc" bash "$ROOT/verify-osrm-image.sh" "$TMP/manifest.json" >/dev/null 2>&1; then echo "FAIL: mismatched image ID accepted" >&2; exit 1; fi
echo "PASS: changed image ID rejected"
if MOCK_IMAGE_DIGEST="ghcr.io/project-osrm/osrm-backend@sha256:dddddddddddddddddddddddddddddddddddddddddddddddddddddddddddddddd" bash "$ROOT/verify-osrm-image.sh" "$TMP/manifest.json" >/dev/null 2>&1; then echo "FAIL: mismatched image digest accepted" >&2; exit 1; fi
echo "PASS: changed image digest rejected"
jq '.osrmImageId="latest"' "$TMP/manifest.json" > "$TMP/invalid.json"
if bash "$ROOT/verify-osrm-image.sh" "$TMP/invalid.json" >/dev/null 2>&1; then echo "FAIL: invalid image ID accepted" >&2; exit 1; fi
echo "PASS: invalid image metadata rejected"
echo "All OSRM image compatibility tests passed."
