#!/usr/bin/env bash
set -euo pipefail
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "$ROOT/../.." && pwd)"
if [[ "$EUID" -ne 0 ]]; then echo "Run with sudo: sudo bash $0" >&2; exit 2; fi
if [[ ! "$REPO_ROOT" =~ ^[a-zA-Z0-9_./-]+$ ]]; then echo "Repository path contains unsupported characters for the systemd unit." >&2; exit 2; fi
command -v systemctl >/dev/null 2>&1 || { echo "systemd is required." >&2; exit 2; }
install -d -m 0755 /etc/sanmaryna
if [[ ! -f /etc/sanmaryna/road-enrichment.env ]]; then
  install -m 0600 "$ROOT/.env.example" /etc/sanmaryna/road-enrichment.env
  echo "Created /etc/sanmaryna/road-enrichment.env from the example."
fi
sed "s|@REPO_DIR@|$REPO_ROOT|g" "$ROOT/systemd/sanmarynago-road-enrichment.service" > /etc/systemd/system/sanmarynago-road-enrichment.service
install -m 0644 "$ROOT/systemd/sanmarynago-road-enrichment.timer" /etc/systemd/system/sanmarynago-road-enrichment.timer
chmod 0644 /etc/systemd/system/sanmarynago-road-enrichment.service
systemctl daemon-reload
echo "Installed the weekly timer but did not enable it."
echo "1. Edit /etc/sanmaryna/road-enrichment.env and set ALLOWED_ORIGINS to the exact HTTPS site origin."
echo "2. Run the initial deployment: cd $ROOT && sudo bash deploy-road-enrichment.sh"
echo "3. Enable weekly refresh: sudo systemctl enable --now sanmarynago-road-enrichment.timer"
echo "4. Inspect with: systemctl list-timers sanmarynago-road-enrichment.timer"
echo "   Logs: journalctl -u sanmarynago-road-enrichment.service"
