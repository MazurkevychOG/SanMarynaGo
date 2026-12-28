#!/usr/bin/env bash
set -euo pipefail

# One-time bootstrap for a clean Ubuntu 22.04/24.04 routing host.
# Run as root: sudo bash install-ubuntu-host.sh [site-origin] [repo-branch]
SITE_ORIGIN="${1:-}"
REPO_BRANCH="${2:-feature/navigation-mvp}"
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
apt-get install -y ca-certificates curl git gnupg jq osmium-tool md5sum coreutils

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
apt-get install -y docker-ce docker-ce-cli containerd.io docker-buildx-plugin docker-compose-plugin nodejs
systemctl enable --now docker
docker compose version
node --version

echo "== Fetch SanMarynaGO navigation infrastructure =="
install -d -m 0755 "$(dirname "$REPO_DIR")"
git clone --depth 1 --branch "$REPO_BRANCH" "$REPO_URL" "$REPO_DIR"
cd "$REPO_DIR"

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
echo "IMPORTANT: no public port was opened and no TLS proxy/domain was configured."
echo "Configure HTTPS reverse proxy paths /routing/ and /road-enrichment/ before using these APIs from browsers."
echo "The Gateway has no active route coverage until a validated regional OSRM graph is deployed and registered."
echo "Review firewall rules; expose only SSH and HTTPS (normally 22/tcp and 443/tcp)."
