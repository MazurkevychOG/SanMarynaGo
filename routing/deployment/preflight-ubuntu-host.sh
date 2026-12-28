#!/usr/bin/env bash
set -euo pipefail

# Read-only readiness check before installing SanMarynaGO routing services.
# Usage: bash preflight-ubuntu-host.sh [routing-domain]
DOMAIN="${1:-}"
MIN_DISK_GB="${MIN_ROUTING_DISK_GB:-30}"
MIN_RAM_GB="${MIN_ROUTING_RAM_GB:-4}"
WARNINGS=0
FAILURES=0
pass(){ echo "[PASS] $*"; }
warn(){ echo "[WARN] $*"; WARNINGS=$((WARNINGS+1)); }
fail(){ echo "[FAIL] $*"; FAILURES=$((FAILURES+1)); }

if [[ -f /etc/os-release ]]; then
  . /etc/os-release
  if [[ "${ID:-}" == ubuntu && ( "${VERSION_ID:-}" == 22.04 || "${VERSION_ID:-}" == 24.04 ) ]]; then
    pass "Supported OS: ${PRETTY_NAME}"
  else
    fail "Supported OS is Ubuntu 22.04 or 24.04; detected ${PRETTY_NAME:-unknown}."
  fi
else
  fail "Cannot identify the operating system (/etc/os-release missing)."
fi

if [[ $EUID -eq 0 ]]; then pass "Running as root"; else warn "Not running as root; bootstrap must later be run with sudo."; fi

RAM_KB="$(awk '/MemTotal:/ {print $2}' /proc/meminfo 2>/dev/null || echo 0)"
RAM_GB=$((RAM_KB / 1024 / 1024))
if (( RAM_GB >= MIN_RAM_GB )); then pass "RAM: ${RAM_GB} GiB (minimum configured: ${MIN_RAM_GB} GiB)"; else fail "RAM: ${RAM_GB} GiB; need at least ${MIN_RAM_GB} GiB. Set MIN_ROUTING_RAM_GB to adjust for a deliberately smaller test host."; fi
DISK_KB="$(df -Pk /opt 2>/dev/null | awk 'NR==2 {print $4}')"
DISK_GB=$((${DISK_KB:-0} / 1024 / 1024))
if (( DISK_GB >= MIN_DISK_GB )); then pass "Free disk under /opt: ${DISK_GB} GiB (minimum configured: ${MIN_DISK_GB} GiB)"; else fail "Free disk under /opt: ${DISK_GB} GiB; need at least ${MIN_DISK_GB} GiB. Larger regional graphs may require substantially more."; fi

for cmd in curl git gpg python3 osmium; do
  if command -v "$cmd" >/dev/null 2>&1; then pass "$cmd is installed"; else warn "$cmd will be installed by the bootstrap script"; fi
done
if command -v docker >/dev/null 2>&1; then
  if docker info >/dev/null 2>&1; then pass "Docker daemon is reachable"; else warn "Docker is installed but daemon is not reachable (may need service start or permissions)"; fi
else
  warn "Docker is not installed yet; bootstrap will install it"
fi

for url in https://github.com https://download.docker.com https://deb.nodesource.com https://dl.cloudsmith.io https://download.geofabrik.de; do
  if curl -fsSI --connect-timeout 5 --max-time 12 "$url" >/dev/null 2>&1; then pass "Network access: $url"; else fail "Cannot reach $url; check outbound DNS, firewall and provider network rules."; fi
done

if [[ -n "$DOMAIN" ]]; then
  if [[ "$DOMAIN" =~ ^[A-Za-z0-9.-]+$ && "$DOMAIN" != .* && "$DOMAIN" != *..* && "$DOMAIN" != *YOUR-* ]]; then
    if getent ahosts "$DOMAIN" >/dev/null 2>&1; then
      pass "DNS resolves for $DOMAIN"
    else
      warn "DNS does not resolve for $DOMAIN yet. Bootstrap may continue, but Caddy must remain stopped until A/AAAA records are correct."
    fi
  else
    fail "Invalid routing hostname: provide a hostname only, without scheme, path or port."
  fi
else
  warn "No routing domain supplied; DNS and automatic TLS cannot be checked."
fi

if command -v ss >/dev/null 2>&1; then
  for port in 80 443; do
    if ss -ltnH "( sport = :$port )" | grep -q .; then
      warn "TCP port $port already has a local listener; check for a reverse-proxy conflict before starting Caddy."
    else
      pass "TCP port $port has no local listener"
    fi
  done
else
  warn "ss is unavailable; local TCP 80/443 conflicts were not checked."
fi

echo
echo "Preflight summary: $FAILURES blocking issue(s), $WARNINGS warning(s)."
if (( FAILURES > 0 )); then
  echo "Resolve blocking issues and rerun this check before installing routing services."
  exit 1
fi
echo "No blocking preflight issues found. This check does not verify provider firewalls, public reachability, TLS issuance, or the RAM/disk needed by a specific OSM extract."
