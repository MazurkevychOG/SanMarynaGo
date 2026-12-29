# Temporary public OSRM demo gateway

This is a **separate, temporary integration-test service**. It does not replace
or modify the normal routing gateway, its registry, or production configuration.

It proxies OSRM-compatible requests to `https://router.project-osrm.org`.
The public OSRM demo is for reasonable non-commercial use, has no uptime or
latency guarantee, and asks clients to send no more than one request per
second. This gateway serializes all upstream requests globally within its
single process to enforce that interval. A per-client limit (10 requests/minute
by default) is applied as an additional safeguard.

Do not use this demo backend for production navigation, commercial traffic,
or as a substitute for our own regional OSRM graphs. It may be unavailable,
slow, rate-limited, or changed by its operator. The configured global bounds
only permit the gateway to forward test coordinates; they do not prove that
every location has routable roads.

## Create the separate Render test service

1. In Render, create a **new** Web Service from this repository. Do not change
   the existing `sanmarynago-routing-gateway` service.
2. Select branch `feature/navigation-mvp`.
3. Set Runtime to Node, Region to Frankfurt, and Instance Type to Free.
4. Set Build Command to:
   `node --check routing/gateway/server.mjs && node --check routing/gateway/demo-server.mjs`
5. Set Start Command to:
   `node routing/gateway/demo-server.mjs`
6. Set Health Check Path to `/health`.
7. Add environment variable `ROUTING_ALLOWED_ORIGINS` with value
   `https://mazurkevychog.github.io`.
8. Deploy the new service. Keep the existing gateway unchanged.

Alternatively, use `render.demo.yaml` as the Blueprint file when creating a
separate Render Blueprint instance. It creates a distinct service named
`sanmarynago-routing-demo`; it does not update the existing service.

## Verify

Replace `YOUR-DEMO-SERVICE.onrender.com` with the hostname Render assigns:

- `/health` should return `{"status":"ok"}`.
- `/v1/regions` should list `public-osrm-demo`.
- A two-coordinate `/route/v1/driving/{lon,lat;lon,lat}?overview=false&steps=true`
  request should return an OSRM JSON response when the public demo is available.

Free Render instances may sleep and have cold-start delays. The demo OSRM
provider itself has no SLA. Route tests should be spaced out; the gateway
enforces at least one second between upstream requests globally per instance.
