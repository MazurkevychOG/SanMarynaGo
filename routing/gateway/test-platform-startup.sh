#!/usr/bin/env bash
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
GATEWAY_DIR="$ROOT/routing/gateway"
PORT="$((20000 + $$ % 20000))"
LOG_FILE="$(mktemp)"
PID=""

cleanup() {
  if [[ -n "$PID" ]]; then
    kill "$PID" 2>/dev/null || true
    wait "$PID" 2>/dev/null || true
  fi
  rm -f "$LOG_FILE"
}
trap cleanup EXIT

command -v curl >/dev/null 2>&1 || { echo "curl is required." >&2; exit 2; }
HOST=127.0.0.1 PORT="$PORT" \
ROUTING_REGISTRY_PATH="$GATEWAY_DIR/regions.example.json" \
ROUTING_ALLOWED_ORIGINS="https://example.test" \
node "$GATEWAY_DIR/server.mjs" >"$LOG_FILE" 2>&1 &
PID="$!"

healthy=false
for _ in $(seq 1 30); do
  if curl -fsS --max-time 2 "http://127.0.0.1:$PORT/health" >/dev/null 2>&1; then
    healthy=true
    break
  fi
  if ! kill -0 "$PID" 2>/dev/null; then
    cat "$LOG_FILE" >&2
    echo "Gateway exited before becoming healthy." >&2
    exit 1
  fi
  sleep 1
done
[[ "$healthy" == true ]] || { cat "$LOG_FILE" >&2; echo "Gateway health check timed out." >&2; exit 1; }

regions="$(curl -fsS "http://127.0.0.1:$PORT/v1/regions")"
node -e 'const x=JSON.parse(process.argv[1]); if (!Array.isArray(x.regions) || x.regions.length !== 0) process.exit(1);' "$regions"

ready_status="$(curl -sS -o /dev/null -w '%{http_code}' "http://127.0.0.1:$PORT/ready")"
[[ "$ready_status" == "503" ]] || { echo "Expected empty registry readiness to return 503, got $ready_status." >&2; exit 1; }

echo "Platform gateway startup tests passed."
