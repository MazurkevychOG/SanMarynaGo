#!/usr/bin/env bash
set -euo pipefail

BASE_URL="${OSRM_BASE_URL:-http://127.0.0.1:5000}"
BASE_URL="${BASE_URL%/}"
ROUTE_URL="${BASE_URL}/route/v1/driving/19.8187,41.3275;19.489,40.466?overview=false&steps=true"

for command in curl jq; do
  if ! command -v "$command" >/dev/null 2>&1; then
    echo "Missing required command: $command" >&2
    exit 2
  fi
done

echo "Checking OSRM route service: $BASE_URL"
response="$(curl --connect-timeout 5 --max-time 45 --fail --silent --show-error "$ROUTE_URL")"

if ! printf '%s' "$response" | jq -e '
  .code == "Ok"
  and (.routes | length > 0)
  and (.routes[0].distance > 0)
  and (.routes[0].duration > 0)
  and ([.routes[0].legs[]?.steps[]?] | length > 0)
' >/dev/null; then
  echo "OSRM did not return a valid driving route with turn-by-turn steps." >&2
  printf '%s\n' "$response" | jq . 2>/dev/null || printf '%s\n' "$response"
  exit 1
fi

printf '%s\n' "$response" | jq -r '
  .routes[0] |
  "Route test passed",
  ("Distance: " + ((.distance / 1000 * 10 | round) / 10 | tostring) + " km"),
  ("Estimated duration: " + ((.duration / 60 | round | tostring)) + " min"),
  ("Turn-by-turn steps: " + ([.legs[]?.steps[]?] | length | tostring))
'
