#!/usr/bin/env bash
set -euo pipefail

# Add or replace one path-prefixed OSRM candidate route in a running Caddy site.
# Usage: configure-caddy-osrm-region.sh REGION_ID LOCAL_PORT [--replace]
REGION_ID="\${1:-}"
LOCAL_PORT="\${2:-}"
REPLACE="\${3:-}"
[[ "$REGION_ID" =~ ^[a-z0-9][a-z0-9-]{1,62}$ ]] || {
  echo "Usage: $0 REGION_ID LOCAL_PORT [--replace]" >&2
  exit 2
}
[[ "$LOCAL_PORT" =~ ^[0-9]+$ ]] && (( LOCAL_PORT >= 1024 && LOCAL_PORT <= 65535 )) || {
  echo "LOCAL_PORT must be between 1024 and 65535." >&2
  exit 2
}
[[ -z "$REPLACE" || "$REPLACE" == "--replace" ]] || {
  echo "The only optional argument is --replace." >&2
  exit 2
}

CADDYFILE="\${CADDYFILE:-/etc/caddy/Caddyfile}"
SNIPPET_DIR="\${CADDY_OSRM_SNIPPET_DIR:-/etc/caddy/sanmarynago/osrm}"
SNIPPET="$SNIPPET_DIR/$REGION_ID.caddy"
IMPORT_LINE="import $SNIPPET_DIR/*.caddy"

for command in caddy install mktemp; do
  command -v "$command" >/dev/null 2>&1 || { echo "Missing required command: $command" >&2; exit 2; }
done
[[ -f "$CADDYFILE" ]] || { echo "Caddyfile not found: $CADDYFILE" >&2; exit 2; }
grep -Fq "$IMPORT_LINE" "$CADDYFILE" || {
  echo "Caddyfile must import regional snippets inside the HTTPS site block:" >&2
  echo "  $IMPORT_LINE" >&2
  exit 2
}
if [[ -e "$SNIPPET" && "$REPLACE" != "--replace" ]]; then
  echo "Snippet already exists: $SNIPPET. Use --replace only for an intentional port change." >&2
  exit 2
fi

install -d -m 0755 "$SNIPPET_DIR"
TEMP_FILE="$(mktemp "$SNIPPET_DIR/.$REGION_ID.XXXXXX")"
BACKUP_FILE=""
HAD_OLD=false
if [[ -e "$SNIPPET" ]]; then
  BACKUP_FILE="$(mktemp "$SNIPPET_DIR/.$REGION_ID.backup.XXXXXX")"
  cp -p "$SNIPPET" "$BACKUP_FILE"
  HAD_OLD=true
fi
cleanup() {
  rm -f "$TEMP_FILE"
  [[ -z "$BACKUP_FILE" ]] || rm -f "$BACKUP_FILE"
}
trap cleanup EXIT

cat > "$TEMP_FILE" <<CADDY
handle_path /osrm/$REGION_ID/* {
    reverse_proxy 127.0.0.1:$LOCAL_PORT
}
CADDY
chmod 0644 "$TEMP_FILE"
mv "$TEMP_FILE" "$SNIPPET"

if ! caddy validate --config "$CADDYFILE" --adapter caddyfile; then
  if [[ "$HAD_OLD" == true ]]; then cp -p "$BACKUP_FILE" "$SNIPPET"; else rm -f "$SNIPPET"; fi
  echo "Caddy validation failed; previous configuration was restored." >&2
  exit 1
fi
if ! caddy reload --config "$CADDYFILE" --adapter caddyfile; then
  if [[ "$HAD_OLD" == true ]]; then cp -p "$BACKUP_FILE" "$SNIPPET"; else rm -f "$SNIPPET"; fi
  caddy validate --config "$CADDYFILE" --adapter caddyfile >/dev/null
  caddy reload --config "$CADDYFILE" --adapter caddyfile >/dev/null || true
  echo "Caddy reload failed; previous configuration was restored." >&2
  exit 1
fi

echo "Caddy now proxies https://YOUR_DOMAIN/osrm/$REGION_ID/* to http://127.0.0.1:$LOCAL_PORT/*"
echo "Verify externally: curl -fsS https://YOUR_DOMAIN/osrm/$REGION_ID/nearest/v1/driving/LON,LAT?number=1"
echo "The Gateway registry is not changed. Promote only after external nearest and route tests pass."
