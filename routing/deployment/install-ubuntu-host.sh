#!/usr/bin/env bash
set -euo pipefail

# One-time bootstrap for a clean Ubuntu 22.04/24.04 routing host.
# Run as root: sudo bash install-ubuntu-host.sh [site-origin] [repo-branch] [routing-domain]
SITE_ORIGIN="${1:-}"
REPO_BRANCH="${2:-feature/navigation-mvp}"
ROUTING_DOMAIN="${3:-}"
REPO_URL="https://github.com/MazurkevychOG/SanMarynaGo.git"
REPO_DIR="${SANMARYNAGO_REPO_DIR:-/opt/sanmarynago}"
CONFIG_DIR="/etc/sanmaryna"

if [[ "$EUID" -ne 0 ]]; then
  echo "Run as root: sudo bash $0 [https://your-site.example] [branch]" >&2
  exit 2
fi
if [[ -z "$SITE_ORIGIN" ]]; then
  read -r -p "SanMarynaGO site origin (for example https://mazurkevychog.github.io): " SITE_ORIGIN
fi
[[ "$SITE_ORIGIN" =~ ^https://[A-Za-z0-9.-]+(:[0-9]+)?$ && "$SITE_ORIGIN" != *YOUR-* ]] || {
  echo "Provide one exact HTTPS origin only (no path or trailing slash)." >&2
  exit 2
}
[[ "$REPO_BRANCH" =~ ^[A-Za-z0-9._/-]+$ ]] || { echo "Invalid Git branch name." >&2; exit 2; }
if [[ -n "$ROUTING_DOMAIN" ]]; then
  [[ "$ROUTING_DOMAIN" =~ ^[A-Za-z0-9.-]+$ && "$ROUTING_DOMAIN" != .* && "$ROUTING_DOMAIN" != *..* ]] || {
    echo "Routing domain must be a hostname only, without scheme, path or port." >&2
    exit 2
  }
fi
bash "$(dirname "$0")/preflight-ubuntu-host.sh" "$ROUTING_DOMAIN"

[[ -f /etc/os-release ]] || { echo "Cannot identify Linux distribution." >&2; exit 2; }
. /etc/os-release
[[ "$ID" == "ubuntu" && ( "$VERSION_ID" == "22.04" || "$VERSION_ID" == "24.04" ) ]] || {
  echo "Supported OS: Ubuntu 22.04 or 24.04. Detected: ${PRETTY_NAME:-unknown}" >&2
  exit 2
}
[[ ! -e "$REPO_DIR" ]] || {
  echo "Repository path already exists: $REPO_DIR. Refusing to overwrite it." >&2
  exit 2
}

export DEBIAN_FRONTEND=noninteractive
apt-get update
apt-get install -y ca-certificates curl git gnupg jq osmium-tool python3-osmium coreutils

echo "== Install Docker Engine and Compose plugin from Docker's official apt repository =="
install -m 0755 -d /etc/apt/keyrings
curl -fsSL "https://download.docker.com/linux/ubuntu/gpg" | gpg --dearmor --yes -o /etc/apt/keyrings/docker.gpg
chmod a+r /etc/apt/keyrings/docker.gpg
ARCH="$(dpkg --print-architecture)"
CODENAME="${VERSION_CODENAME:-$UBUNTU_CODENAME}"
echo "deb [arch=$ARCH signed-by=/etc/apt/keyrings/docker.gpg] https://download.docker.com/linux/ubuntu $CODENAME stable" > /etc/apt/sources.list.d/docker.list

echo "== Install Node.js 22 for host-side registry validation =="
curl -fsSL https://deb.nodesource.com/setup_22.x | bash -
apt-get update
apt-get install -y docker-ce docker-ce-cli containerd.io docker-buildx-plugin docker-compose-plugin nodejs restic
systemctl enable --now docker

echo "== Install Caddy from its official stable apt repository =="
install -m 0755 -d /usr/share/keyrings
curl -1sLf 'https://dl.cloudsmith.io/public/caddy/stable/gpg.key' | gpg --dearmor --yes -o /usr/share/keyrings/caddy-stable-archive-keyring.gpg
curl -1sLf 'https://dl.cloudsmith.io/public/caddy/stable/debian.deb.txt' > /etc/apt/sources.list.d/caddy-stable.list
apt-get update
apt-get install -y caddy
systemctl disable --now caddy

docker compose version
node --version

echo "== Fetch SanMarynaGO navigation infrastructure =="
install -d -m 0755 "$(dirname "$REPO_DIR")"
git clone --depth 1 --branch "$REPO_BRANCH" "$REPO_URL" "$REPO_DIR"
cd "$REPO_DIR"

install -d -m 0755 /etc/caddy/sanmarynago/osrm
printf "# Regional OSRM routes are added here.\\n" > /etc/caddy/sanmarynago/osrm/00-placeholder.caddy
chmod 0644 /etc/caddy/sanmarynago/osrm/00-placeholder.caddy
install -m 0644 "$REPO_DIR/routing/deployment/Caddyfile.example" /etc/caddy/sanmarynago/Caddyfile.example
if [[ -n "$ROUTING_DOMAIN" ]]; then
  sed "s/routing.example.net/$ROUTING_DOMAIN/g" "$REPO_DIR/routing/deployment/Caddyfile.example" > /etc/caddy/Caddyfile
  caddy validate --config /etc/caddy/Caddyfile --adapter caddyfile
  echo "Caddy configured for $ROUTING_DOMAIN but remains stopped until DNS and firewall are verified."
else
  echo "Caddy is installed but disabled. Configure /etc/caddy/Caddyfile after obtaining a domain."
fi

install -d -m 0755 "$CONFIG_DIR"
cat > "$CONFIG_DIR/routing.env" <<EOF
ROUTING_ALLOWED_ORIGINS=$SITE_ORIGIN
ALLOWED_ORIGINS=$SITE_ORIGIN
GATEWAY_PORT=8080
ROAD_ENRICHMENT_PORT=8082
OSM_DATASET_NAME=albania
OSM_REGION_PATH=europe/albania
EOF
chmod 0600 "$CONFIG_DIR/routing.env"

cat > "$CONFIG_DIR/road-enrichment.env" <<EOF
ALLOWED_ORIGINS=$SITE_ORIGIN
OSM_DATASET_NAME=albania
OSM_REGION_PATH=europe/albania
ROAD_ENRICHMENT_PORT=8082
EOF
chmod 0600 "$CONFIG_DIR/road-enrichment.env"

echo "== Deploy Gateway and road-enrichment services =="
set -a
. "$CONFIG_DIR/routing.env"
set +a
bash "$REPO_DIR/routing/deployment/deploy-routing-host.sh"

echo "== Install routing backup tooling (timers remain disabled until storage is configured) =="
install -d -m 0700 /etc/sanmarynago
install -m 0644 "$REPO_DIR/routing/backup/routing-backup.env.example" /etc/sanmarynago/routing-backup.env.example
install -m 0644 "$REPO_DIR"/routing/backup/systemd/*.service /etc/systemd/system/
install -m 0644 "$REPO_DIR"/routing/backup/systemd/*.timer /etc/systemd/system/
install -m 0644 "$REPO_DIR/routing/deployment/systemd/sanmarynago-storage-monitor.service" /etc/systemd/system/
install -m 0644 "$REPO_DIR/routing/deployment/systemd/sanmarynago-storage-monitor.timer" /etc/systemd/system/
install -m 0644 "$REPO_DIR/routing/deployment/routing-storage-monitor.env.example" /etc/sanmarynago/routing-storage-monitor.env.example
install -m 0644 "$REPO_DIR"/routing/osrm/systemd/sanmarynago-osrm-reclaim.service /etc/systemd/system/
install -m 0644 "$REPO_DIR"/routing/osrm/systemd/sanmarynago-osrm-reclaim.timer /etc/systemd/system/
install -m 0644 "$REPO_DIR"/routing/osrm/systemd/sanmarynago-osrm-freshness.service /etc/systemd/system/
install -m 0644 "$REPO_DIR"/routing/osrm/systemd/sanmarynago-osrm-freshness.timer /etc/systemd/system/
systemctl daemon-reload

echo "== Install and enable weekly road-data refresh =="
bash "$REPO_DIR/routing/enrichment/install-systemd.sh"
systemctl enable --now sanmarynago-road-enrichment.timer

echo
echo "Bootstrap completed."
echo "Repository: $REPO_DIR"
echo "Private configuration: $CONFIG_DIR/"
echo "Gateway:         http://127.0.0.1:8080"
echo "Road enrichment: http://127.0.0.1:8082"
echo "Weekly refresh:   systemctl list-timers sanmarynago-road-enrichment.timer"
echo
echo "Caddy package is installed; service activation depends on domain/DNS readiness."
echo "Configure and start Caddy after DNS points to this host; allow inbound TCP 80/443 in provider and host firewalls."
echo "The Gateway has no active route coverage until a validated regional OSRM graph is deployed and registered."
echo "Encrypted routing backup units are installed but disabled. Configure /etc/sanmarynago/routing-backup.env and the Restic password before enabling them."
echo "Storage monitoring timer is installed but disabled. Configure /etc/sanmarynago/routing-storage-monitor.env and enable sanmarynago-storage-monitor.timer when ready."
echo "Safe OSRM old-version cleanup timer is installed but disabled. Review routing/osrm/README.md, then enable sanmarynago-osrm-reclaim.timer when ready."
echo "Active OSRM graph freshness timer is installed but disabled. Create/configure the dedicated osrm account and data permissions, then enable sanmarynago-osrm-freshness.timer when ready."
echo "Review firewall rules; expose only SSH and HTTPS (normally 22/tcp, 80/tcp and 443/tcp)."
