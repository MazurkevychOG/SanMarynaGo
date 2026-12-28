#!/usr/bin/env bash
set -euo pipefail
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT
mkdir -p "$TMP/bin" "$TMP/root"
cp "$SCRIPT_DIR/detect-host-profile.sh" "$TMP/root/"
cp "$SCRIPT_DIR/allocate-runtime-resources.sh" "$TMP/root/"
cat > "$TMP/bin/nproc" <<'MOCK'
#!/usr/bin/env bash
echo 8
MOCK
cat > "$TMP/bin/docker" <<'MOCK'
#!/usr/bin/env bash
if [[ "$1" == "ps" ]]; then
  if [[ -n "${MOCK_CONTAINERS:-}" ]]; then printf '%s\n' "$MOCK_CONTAINERS"; fi
elif [[ "$1" == "inspect" ]]; then
  case "$4" in
    c1) echo "${MOCK_LABELS_C1:-2|2|4294967296|albania}" ;;
    c2) echo "${MOCK_LABELS_C2:-2|2|4294967296|greece}" ;;
    *) exit 1 ;;
  esac
else exit 1; fi
MOCK
chmod +x "$TMP/bin/"*
export PATH="$TMP/bin:$PATH" OSRM_HOST_CPU_OVERRIDE=8 OSRM_HOST_MEMORY_BYTES_OVERRIDE=$((16*1024*1024*1024))
MOCK_CONTAINERS=""
export MOCK_CONTAINERS
RESULT="$(bash "$TMP/root/allocate-runtime-resources.sh" croatia 2>/dev/null)"
grep -q 'OSRM_ALLOCATED_THREADS="6"' <<< "$RESULT"
MOCK_CONTAINERS=$'c1\nc2'
RESULT="$(bash "$TMP/root/allocate-runtime-resources.sh" croatia 2>/dev/null)"
grep -q 'OSRM_ALLOCATED_THREADS="2"' <<< "$RESULT"
MOCK_LABELS_C2="|2|4294967296|greece"
export MOCK_LABELS_C2
if bash "$TMP/root/allocate-runtime-resources.sh" croatia >/dev/null 2>&1; then
  echo "Expected fail-closed behavior for an unlabeled allocation." >&2; exit 1
fi
echo "OSRM runtime allocation tests passed."
