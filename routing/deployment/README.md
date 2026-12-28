# Shared Linux host deployment

This folder coordinates the two always-on HTTP services on one Linux Docker host:

- **Routing Gateway** — stable client endpoint and regional OSRM selection.
- **Road enrichment** — optional OSM road-condition advisory endpoint.

Regional OSRM graph containers remain independently versioned and are started by the candidate lifecycle scripts in `../osrm/`. This separation is intentional: updating the Gateway or enrichment API must not replace a live routing graph.

## Host requirements

- Linux server (Debian/Ubuntu recommended)
- Docker Engine and Docker Compose v2
- Node.js 20+ on the host
- `curl`, `jq`, `osmium-tool`, `md5sum`, `sha256sum`
- A domain with HTTPS/TLS reverse proxy (Nginx, Caddy or equivalent)
- Enough RAM, CPU and disk for the chosen OSM regional graph; test capacity before production

On Debian/Ubuntu, the road-data utility can be installed with:

~~~bash
sudo apt-get update
sudo apt-get install -y curl jq osmium-tool
~~~

Install Docker Engine/Compose from the official Docker instructions for the selected Linux distribution. Keep Docker and OS packages updated.

## Automated clean Ubuntu installation

For a new Ubuntu 22.04 or 24.04 server, the repository includes a one-time bootstrap script. It installs Docker Engine/Compose from Docker's official apt repository, Node.js 22, Git and the OSM data tools; clones this branch; creates private configuration under `/etc/sanmaryna/`; deploys Gateway and road enrichment; and enables the weekly enrichment refresh timer.

First run the read-only readiness check (it does not install or change anything):\n\n~~~bash\nbash preflight-ubuntu-host.sh routing.example.net\n~~~\n\nIt checks Ubuntu version, available RAM/disk, outbound access to required package/data hosts, DNS resolution when a domain is supplied, and local port conflicts. The bootstrap runs this check automatically before installing packages. Default minimums are 4 GiB RAM and 30 GiB free disk under `/opt`; override with `MIN_ROUTING_RAM_GB` and `MIN_ROUTING_DISK_GB` for a small test host. Larger extracts can require substantially more resources. Provider firewall reachability and actual graph capacity still require separate verification.\n\nRun from a fresh server as root (or with sudo):

~~~bash
sudo bash install-ubuntu-host.sh https://your-site.example feature/navigation-mvp routing.example.net
~~~

Use the exact HTTPS origin of the site that will call the APIs. If omitted, the script asks interactively. The default repository location is `/opt/sanmarynago`; override it with `SANMARYNAGO_REPO_DIR` if required. The script deliberately refuses to overwrite an existing repository directory. It supports Ubuntu 22.04 and 24.04 only.

The script installs Caddy from its official stable apt repository but leaves its service stopped. If the optional third argument `routing.example.net` is supplied, it writes and validates a Caddy site configuration for that hostname; it still does not start Caddy because DNS and firewall readiness must be checked first. Without the third argument, it leaves a Caddyfile template under `/etc/caddy/sanmarynago/`. After confirming the domain points to this server and inbound TCP 80/443 are allowed, start Caddy with `sudo systemctl enable --now caddy`. Caddy then obtains and renews the TLS certificate automatically. The script does not change cloud firewall/security-list rules, open public ports, or deploy an OSRM graph. Keep SSH available. The Gateway will report no route coverage until a regional OSRM candidate has passed route tests and been promoted.

Private settings are stored in `/etc/sanmaryna/routing.env` and `/etc/sanmaryna/road-enrichment.env` with root-only permissions. The weekly timer uses the latter. To inspect it:

~~~bash
sudo systemctl list-timers sanmarynago-road-enrichment.timer
sudo journalctl -u sanmarynago-road-enrichment.service --no-pager -n 100
~~~

This bootstrap has not been executed on a real host in this repository's CI; test it on a fresh disposable Ubuntu VM before using it on a production machine.

## First deployment

Use a stable checkout path, for example `/opt/sanmarynago`. From the repository root:

~~~bash
cd /opt/sanmarynago/routing/deployment
~~~

Set both exact browser origins. The Gateway and enrichment API have separate CORS settings:

~~~bash
export ROUTING_ALLOWED_ORIGINS='https://your-site.example'
export ALLOWED_ORIGINS='https://your-site.example'
export GATEWAY_PORT=8080
export ROAD_ENRICHMENT_PORT=8082
~~~

The values must be origins only (scheme + hostname + optional port; no path). Then run:

~~~bash
bash deploy-routing-host.sh
~~~

The script validates the private Gateway registry, builds and checksum-verifies road data, deploys the enrichment API, deploys the Gateway and checks both local health endpoints. It binds both APIs to loopback; it does not expose public ports, create DNS/TLS, or alter the active regional registry. The first road-data build can take a while.

The first run creates `../gateway/config/regions.json` from the empty example if it does not exist. This is private host configuration and must not be committed. An empty registry means the Gateway process is healthy but has no route coverage: `/health` returns 200 while `/ready` returns 503 until an enabled regional backend is configured.

## HTTPS reverse proxy

Example Nginx locations (inside the TLS-enabled server block):

~~~nginx
location /routing/ {
    proxy_pass http://127.0.0.1:8080/;
    proxy_http_version 1.1;
    proxy_set_header Host $host;
    proxy_set_header X-Real-IP $remote_addr;
    proxy_set_header X-Forwarded-For $proxy_add_x_forwarded_for;
    proxy_set_header X-Forwarded-Proto $scheme;
}

location /road-enrichment/ {
    proxy_pass http://127.0.0.1:8082/;
    proxy_http_version 1.1;
    proxy_set_header Host $host;
    proxy_set_header X-Real-IP $remote_addr;
    proxy_set_header X-Forwarded-For $proxy_add_x_forwarded_for;
    proxy_set_header X-Forwarded-Proto $scheme;
}
~~~

The trailing slash strips the public prefix. Thus public route requests use `/routing/route/v1/driving/...`, and enrichment requests use `/road-enrichment/v1/enrich`. Test both endpoints over HTTPS from outside the server before configuring the web client.


### Caddy option (automatic HTTPS)

For a simpler first-host setup, the bootstrap script installs Caddy. If you did not provide a routing domain during bootstrap, copy `/etc/caddy/sanmarynago/Caddyfile.example` to `/etc/caddy/Caddyfile`, replace `routing.example.net` with a domain you control, and create the regional snippets directory plus its initial placeholder. Ensure DNS A/AAAA records point to this host and allow inbound TCP 80 and 443 in the host and provider firewall. Then validate and start Caddy; it will obtain and renew the certificate automatically.

The example proxies `/routing/*` to the Gateway and `/road-enrichment/*` to road enrichment, stripping each prefix. It also imports per-region OSRM snippets from `/etc/caddy/sanmarynago/osrm/`. After copying and editing the Caddyfile, validate and reload it:

~~~bash
sudo install -d -m 0755 /etc/caddy/sanmarynago/osrm
printf '# No regional OSRM routes configured yet.\\n' | sudo tee /etc/caddy/sanmarynago/osrm/00-placeholder.caddy >/dev/null
sudo caddy validate --config /etc/caddy/Caddyfile --adapter caddyfile
sudo systemctl enable --now caddy
~~~

After a regional OSRM candidate is running on loopback (for example port 5101), add its HTTPS path:

~~~bash
sudo bash routing/deployment/configure-caddy-osrm-region.sh albania 5101
~~~

This creates `/osrm/albania/* -> 127.0.0.1:5101/*`, validates the complete Caddyfile and reloads Caddy. Existing snippets are not overwritten unless `--replace` is supplied. The script does not alter the Gateway registry. Set the candidate `baseUrl` to `https://YOUR_DOMAIN/osrm/albania`, verify public HTTPS nearest and route requests, and only then promote the candidate. The same pattern works for other region IDs and ports.

Caddy automatic TLS requires a real domain you control; a GitHub Pages hostname is not a substitute. Do not open OSRM or Gateway loopback ports publicly.

## Add the first regional OSRM graph

Follow `../osrm/README.md` to build an immutable graph and start a parallel candidate. Configure a reverse-proxy path for the candidate's own loopback port, then verify its public HTTPS nearest and route endpoints. Only after external checks pass should the candidate be promoted into `../gateway/config/regions.json` using the Gateway promotion tool.

The Gateway registry stores public HTTPS backend URLs, not localhost URLs. This ensures the Gateway can use the same verified HTTPS endpoint as the external health check and avoids relying on host-network shortcuts. Keep the old OSRM container running during the observation/rollback window.

## Operations

- Gateway logs: `docker compose -f ../gateway/docker-compose.yml -p sanmarynago-gateway logs --tail=100`
- Enrichment logs: `docker compose -f ../enrichment/docker-compose.yml -p sanmarynago-enrichment logs --tail=100`
- Gateway process health: `curl -fsS http://127.0.0.1:8080/health`
- Gateway backend readiness: `curl -i http://127.0.0.1:8080/ready`
- Enrichment health: `curl -fsS http://127.0.0.1:8082/health`

The weekly enrichment refresh timer remains installed through `../enrichment/install-systemd.sh`; configure its private environment file and enable it as described in `../enrichment/README.md`. OSRM graph refresh remains a separate candidate build and explicit promotion workflow.

## Security and cost

Both APIs bind to loopback by default. Do not publish their container ports directly. Use HTTPS, firewall rules, reverse-proxy request limits and exact CORS origins. The in-process Gateway rate limiter is not a substitute for proxy-level protection. OSM data is © OpenStreetMap contributors and subject to ODbL. The software uses no paid routing API; the Linux host itself may incur hosting charges. No server is provisioned by this repository.

## Encrypted routing backups\n\nThe Ubuntu bootstrap installs Restic and the backup/restore-verification systemd units, but deliberately leaves both timers disabled until a remote repository and encryption password are configured. This avoids silently creating a backup on the same server disk or starting with missing credentials.\n\nFollow `../backup/README.md` to configure a remote S3-compatible or SFTP repository, initialize it, and enable the daily backup and weekly restore-verification timers. The backup includes the private routing registry, completed OSRM graph versions and relevant server configuration inside Restic's encrypted repository. It refuses to report success if an active graph is missing. The weekly job restores the active registry and graphs into a temporary location, validates them, and checks a subset of repository data.\n\nDo not treat a same-disk local repository as disaster recovery. Keep the Restic password and remote-storage credentials separately from the host and repository.\n\n## Current deployment status

This is a deployment package, not a running server. No host, domain, TLS certificate, regional graph or public endpoint has been provisioned yet. The script has not been executed against a real Linux host; real data build time, RAM/disk use and route coverage still need first-host validation.


## Temporary free PaaS deployment (Gateway only)

The repository root contains a `render.yaml` Blueprint for a temporary Node.js deployment on Render's Free web-service plan. It deploys only the lightweight Routing Gateway; it does **not** build OSM data, run OSRM, deploy road enrichment, or store user/card data.

1. Connect the GitHub repository to Render and create a new Blueprint from the repository.
2. Select branch `feature/navigation-mvp` while the navigation MVP is being developed.
3. When prompted for `ROUTING_ALLOWED_ORIGINS`, enter the exact HTTPS origin of the SanMarynaGO site (for example `https://mazurkevychog.github.io`, without a path or trailing slash).
4. Deploy and wait for the `/health` check to pass.
5. Copy the generated `https://....onrender.com` address. Do not configure the navigation client to use it until a real routing backend is available and the endpoint has been tested.

The Blueprint uses the tracked empty example registry. Therefore `/health` should return 200, `/v1/regions` should return an empty list, `/ready` should return 503, and route requests will report no routing coverage. This is an intentional infrastructure smoke test, not a working navigation backend.

**Free-plan limitations:** Render's Free web service has 512 MB RAM, spins down after 15 minutes without inbound traffic and can take about a minute to wake. Its filesystem is ephemeral, and it can restart at any time. Render documents these restrictions and says Free instances are for testing/hobby use, not production. Consequently this deployment is for validating the server interface and deployment pipeline only; do not promise uninterrupted navigation to the 50-user audience on this tier. See [Render Free instances](https://render.com/docs/free).

No user accounts, Supabase data, uploaded media, or card records are moved to Render. Keep Supabase as the data/auth/storage layer. The future VPS deployment remains the production path for an always-on Gateway and regional OSRM graphs. The client should use one configurable Gateway base URL so changing providers later requires configuration rather than rewriting routing logic.

The Render Blueprint can be reviewed or removed independently. It does not modify the existing Ubuntu/Docker deployment scripts or the OSRM build pipeline.
