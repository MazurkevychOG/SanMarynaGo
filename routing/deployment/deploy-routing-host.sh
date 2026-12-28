#!/usr/bin/env bash
set -euo pipefail

# Bring up the shared-host routing control plane and optional road enrichment.
# Regional OSRM graphs remain independently versioned candidate containers.
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ROUTING_ROOT="$(cd "$ROOT/.." && pwd)"
GATEWAY_DIR="$ROUTING_ROOT/gateway"
ENRICHMENT_DIR="$ROUTING_ROOT/enrichment"

: "${ROUTING_ALLOWED_ORIGINS:?Set exact HTTPS site origin(s) in ROUTING_ALLOWED_ORIGINS}"
: "${ALLOWED_ORIGINS:?Set exact HTTPS site origin(s) in ALLOWED_ORIGINS}"
GATEWAY_PORT="${GATEWAY_PORT:-8080}"
ROAD_ENRICHMENT_PORT="${ROAD_ENRICHMENT_PORT:-8082}"

for command in docker curl node; do
  command -v "$command" >/dev/null 2>&1 || { echo "Missing required command: $command" >&2; exit 2; }
done
docker compose version >/dev/null 2>&1 || { echo "Docker Compose v2 is required." >&2; exit 2; }

validate_origins() {
  local list="$1" item
  IFS=',' read -r -a values <<< "$list"
  for item in "${values[@]}"; do
    [[ "$item" =~ ^https://[A-Za-z0-9.-]+(:[0-9]+)?$ && "$item" != *YOUR-* ]] || {
      echo "Invalid HTTPS origin: $item (use scheme + host only)." >&2
      exit 2
    }
  done
}
validate_origins "$ROUTING_ALLOWED_ORIGINS"
validate_origins "$ALLOWED_ORIGINS"

[[ "$GATEWAY_PORT" =~ ^[0-9]+$ ]] && (( GATEWAY_PORT >= 1024 && GATEWAY_PORT <= 65535 )) || { echo "Invalid GATEWAY_PORT." >&2; exit 2; }
[[ "$ROAD_ENRICHMENT_PORT" =~ ^[0-9]+$ ]] && (( ROAD_ENRICHMENT_PORT >= 1024 && ROAD_ENRICHMENT_PORT <= 65535 )) || { echo "Invalid ROAD_ENRICHMENT_PORT." >&2; exit 2; }
[[ "$GATEWAY_PORT" != "$ROAD_ENRICHMENT_PORT" ]] || { echo "Gateway and enrichment ports must differ." >&2; exit 2; }

if [[ ! -f "$GATEWAY_DIR/config/regions.json" ]]; then
  install -d "$GATEWAY_DIR/config"
  cp "$GATEWAY_DIR/regions.example.json" "$GATEWAY_DIR/config/regions.json"
  echo "Created private Gateway registry from the empty example."
fi
node "$GATEWAY_DIR/validate-registry.mjs" "$GATEWAY_DIR/config/regions.json" --strict

echo "== 1/3: build road data and deploy road-enrichment API =="
export ALLOWED_ORIGINS ROAD_ENRICHMENT_PORT
bash "$ENRICHMENT_DIR/deploy-road-enrichment.sh"

echo
echo "== 2/3: deploy routing Gateway =="
export ROUTING_ALLOWED_ORIGINS GATEWAY_PORT
GATEWAY_BIND_ADDRESS=127.0.0.1 docker compose -f "$GATEWAY_DIR/docker-compose.yml" -p sanmarynago-gateway up -d --build

echo
echo "== 3/3: verify local service health =="
for service in "gateway:$GATEWAY_PORT/health" "road-enrichment:$ROAD_ENRICHMENT_PORT/health"; do
  name="${service%%:*}"
  endpoint="${service#*:}"
  ready=false
  for _ in $(seq 1 30); do
    if curl -fsS --max-time 3 "http://127.0.0.1:$endpoint" >/dev/null; then ready=true; break; fi
    sleep 2
  done
  [[ "$ready" == true ]] || { echo "$name failed its local health check." >&2; exit 1; }
  echo "$name: healthy"
done

echo
echo "Shared-host services are running on loopback:"
echo "  Gateway:         http://127.0.0.1:$GATEWAY_PORT"
echo "  Road enrichment: http://127.0.0.1:$ROAD_ENRICHMENT_PORT"
echo "Configure HTTPS reverse-proxy locations before enabling the browser endpoints."
echo "Gateway /ready remains 503 until at least one enabled regional OSRM backend is registered and reachable."
echo "Regional OSRM graph builds and candidate rollouts remain separate; this script does not promote routes."
