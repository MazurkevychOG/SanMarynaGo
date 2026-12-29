# Navigation MVP — development branch

Branch: `feature/navigation-mvp` (created from `main`).

## Isolation
The first navigation prototype is a standalone page. It does not modify `index.html`, the existing map, audio guide, service worker, Supabase schema, or production Pages configuration.

## Prototype scope
- MapLibre GL JS world map with no country boundary clamp; region/country focus can be applied through configuration.
- OpenStreetMap raster tiles with visible attribution.
- Current-position request and continuous foreground GPS updates.
- Instant local SanMarynaGO catalogue search plus global address/geographic search through a configurable Nominatim-compatible geocoder; optional country/viewbox filters are configuration-only.
- Destination selection from search or map click.
- Driving route preview with alternative routes, fastest-route default selection, distance/ETA comparisons and manual route selection using an isolated routing-provider adapter (currently configured for the public OSRM demo endpoint).
- Normalized route response shape so a future OSRM/Valhalla/self-hosted provider can be substituted without changing navigation UI or guidance logic.
- Responsive dark/light UI for desktop and mobile browsers, with safe-area-aware controls and a compact bottom guidance panel on phones during active navigation.

## Important free-service limitations
- Public OSM tile servers are community infrastructure, not an unlimited free tile CDN. Do not bulk-download tiles or use this endpoint for offline packages. Before public launch, select a compliant tile host or self-host tiles.
- The default Nominatim public service has a strict usage policy and is suitable only for low-volume development/testing, not unrestricted production autocomplete. The geocoder is isolated behind `searchGeocoder()` and can be pointed at a compatible self-hosted endpoint with `window.SANMARYNA_GEOCODING_URL` before the navigation script loads.
- The public OSRM demo server has no production SLA and this prototype only requests driving routes. Walking mode is displayed as planned but is not falsely presented as implemented.
- The current prototype is foreground web GPS only. Reliable background navigation while the phone is locked requires native platform work and device testing.

## Next implementation stages
1. Validate map rendering, GPS permissions, search and driving route on desktop/iOS/Android (manual device testing is still required).
2. Connect a self-hosted/open routing service for production use; the adapter is now in place, but the public OSRM demo remains the active test provider.
3. Add walking routes through a provider with coverage for the requested region.
4. Integrate existing SanMarynaGO Audio Guide playback priority without duplicating audio playback logic.
5. Design regional offline map packages and local routing with a lawful data distribution strategy.
6. Add native iOS/Android wrappers or native apps for dependable background GPS and locked-screen behavior.

## Routing adapter
`navigation.html` calls `requestDrivingRoute(from, to)`, which returns `{ routes, provider }`; each normalized route contains `{ geometry, distance, duration, steps }`. The OSRM adapter requests alternatives, validates each candidate independently and discards incomplete candidates. The fastest valid candidate is selected initially; users can choose another route before starting navigation. The selected route is highlighted on the map, while other candidates remain visible for comparison. During an active reroute, the fastest returned candidate is selected automatically so navigation can continue without an interruption. The active adapter is selected by `ROUTING_CONFIG`. Keep provider-specific response parsing inside the adapter; do not couple UI or guidance code to a provider's raw response. The current OSRM demo endpoint is for testing only and has no production SLA.

## Route progress and maneuver validation

Route requests are abortable and sequence-guarded. Changing the destination cancels any in-flight route request and clears the old route; a late response from an earlier request cannot overwrite a newer route. The same guard protects reroutes from stale responses.

Voice guidance announces meaningful turns in two stages. The first warning adapts to speed and maneuver complexity (350–1,100 m); the final warning is 150 m for ordinary turns or 220 m for complex maneuvers. Repeated announcements are suppressed, and the voice toggle can disable or re-enable spoken guidance. During active navigation, the map follows the GPS position with a smoothed direction-of-travel bearing when the device reports a reliable heading and is moving; manual map movement pauses follow mode. The location control resumes following, while Route overview fits the full route without ending navigation. GPS off-route detection adapts its distance threshold to reported horizontal accuracy (with a bounded maximum) and requires three consecutive off-route samples before requesting a reroute. A single noisy GPS fix therefore does not immediately trigger a route recalculation; the sample counter resets when the device returns within the threshold or a new route is accepted. Navigation progress is measured against the routed geometry rather than the straight-line distance to the destination. The client projects the GPS position onto route segments, estimates distance traveled along the route, and uses that value for remaining distance, progress percentage and ETA. When a reliable current GPS heading is available above 7.2 km/h, route matching also applies a modest direction-alignment score to distinguish overlapping or crossing route sections; the nearest lateral distance remains separately measured for off-route detection. Stale or unavailable headings are not used. This improves ambiguity handling at junctions and parallel road sections without allowing heading alone to override a substantially closer route match. Maneuver locations are projected onto the same geometry and kept in route order, so a GPS update that jumps past a turn can advance the instruction instead of waiting forever for the device to come within a small radius. Arrival requires both a short remaining route distance and proximity to the destination.

The OSRM adapter rejects incomplete geometries, non-positive distance/duration and responses without maneuver steps. `routing/test-route-progress.mjs` tests on-route progress, lateral GPS offset and off-route detection. GitHub Actions runs JavaScript syntax checks, route-progress tests and shell syntax checks on navigation changes. Automated geometry tests do not replace real-device GPS and route testing.

## Self-hosted regional routing package

A reusable regional OSRM deployment package is available under `routing/osrm/`:
- `build-region.sh` downloads any Geofabrik extract, verifies MD5, records SHA-256/source timestamp, and builds an immutable versioned MLD graph without overwriting the live graph.
- When two known routable coordinates are supplied, it starts a temporary OSRM instance and verifies a real route before marking the build validated. Repeated scheduled runs skip an unchanged, already validated extract/image.
- `docker-compose.yml` can serve a versioned graph; separate Compose project names and ports support blue/green candidate instances.
- `systemd/` contains an optional weekly Linux timer. It builds and tests candidate graphs; it does not silently promote or replace the active service.
- `build-albania.sh` remains a backward-compatible shortcut only; the architecture and builder remain global.
- `routing/osrm/README.md` and `routing/osrm/systemd/README.md` document setup, refresh and rollback.

The navigation client accepts an optional `window.SANMARYNA_ROUTING_BASE_URL` value set before the navigation script loads. In the isolated `feature/navigation-mvp` test branch, the default is the temporary Render gateway `https://sanmarynago-routing-demo.onrender.com`, which proxies the public OSRM demo with a global one-request-per-second throttle and a per-client rate limit. This endpoint is for non-commercial integration testing only; it is not a production routing service. Before merging Navigation into production, explicitly configure `window.SANMARYNA_ROUTING_BASE_URL` to the production gateway or a validated self-hosted gateway. An optional `window.SANMARYNA_ALLOW_PUBLIC_ROUTING_FALLBACK = true` enables a fallback to the public demo only when a custom primary endpoint fails; fallback use is explicitly displayed in the route status and is disabled by default. Do not switch production clients until the self-hosted service is deployed behind HTTPS, CORS is verified, rate limits and monitoring are configured, and real-device tests pass.

This repository does not include a running server or any paid hosting. The OSRM container image currently defaults to `latest` for initial development; pin a tested image version or digest before production.


## Hosting evaluation (next infrastructure task)

Before paying for a VPS, compare free and low-cost hosting options against the actual OSRM requirements: persistent Docker container, sufficient RAM and disk for the selected regional MLD graph, CPU for route requests, network egress, HTTPS/custom domain, and acceptable service limits. A free tier is acceptable only if it permits continuous operation and passes route and load tests; do not activate a paid plan without explicit approval. Until then, development continues against the public OSRM demo, with its availability and usage limitations.

## Preview
Open `navigation.html` from this branch in a static preview environment. GitHub Pages production settings remain unchanged, so this branch is not automatically published at the existing production URL.


## Alternative driving routes

The route request asks OSRM for alternatives. Each returned candidate is independently checked for usable GeoJSON geometry, positive distance/duration and turn instructions. Invalid candidates are ignored; if none remain, route building fails safely. The fastest candidate is selected by default. Before navigation starts, the route chooser displays each option's distance and rounded ETA, marks the fastest option, and shows the time difference against it. The selected line is highlighted while other route geometries remain visible. Selecting an alternative rebuilds the active route's progress measurements and maneuver sequence. During automatic off-route recalculation, the fastest candidate is chosen automatically to avoid interrupting guidance with a manual prompt. OSRM may return only one route for some origin/destination pairs; the chooser is hidden in that case.


## Search and geocoding

SanMarynaGO catalogue search runs locally against the loaded place list and remains available even when external geocoding is unavailable. Address search is isolated in `searchGeocoder()` and uses a Nominatim-compatible endpoint configured by `window.SANMARYNA_GEOCODING_URL` (default: public Nominatim). Requests are debounced, prior requests are aborted, and sequence guards prevent older responses from replacing newer search results. Search is global by default. Optional country-code and geographic-viewbox filters can be supplied through configuration; returned coordinates are validated against global latitude/longitude bounds before display. This adapter makes it possible to switch to a self-hosted geocoder without changing search UI. Public Nominatim remains a low-volume development dependency until a compliant production geocoder is deployed.


## Speed-aware voice guidance

Voice guidance remains optional and can be switched off at any time. The first spoken maneuver warning adapts to current GPS speed: 350 m below 40 km/h, 500 m from 40 to below 70 km/h, and 800 m from 70 km/h upward. Complex maneuvers use 700 m at lower speeds or 1,100 m at higher speeds; the final warning is 220 m for complex maneuvers and 150 m for ordinary turns. Each stage is announced once per maneuver; advancing to the next maneuver resets the stages. The speed-aware thresholds are covered by automated tests. Voice output uses the browser speech engine and therefore depends on platform/browser speech support; this does not provide guaranteed background audio or locked-screen navigation.


## GPS signal quality handling

During active navigation, route progress, maneuver advancement, off-route detection and camera following use GPS fixes only when reported horizontal accuracy is greater than 0 m and no worse than 75 m. Less accurate or unknown fixes do not advance guidance or trigger rerouting; the map marker may still reflect the latest reported position. The status indicates when guidance is waiting for a better fix. When GPS callbacks report a signal error, guidance pauses and the status explains that it will resume when signal returns. This is a browser foreground behavior, not a guarantee of background GPS on iOS/Android.


## GPS position jump protection

During active navigation, each usable GPS fix is checked against the previous usable fix using the elapsed timestamp, reported speed and horizontal accuracy. A fix that implies implausibly fast movement is ignored for route progress, maneuver advancement, off-route detection, camera following and heading smoothing. Its marker may still show the latest reported coordinates, and the rejected position becomes the new comparison baseline so navigation can recover on the next stable fix instead of remaining stuck. The elapsed-time contribution is capped after long gaps, and duplicate or out-of-order timestamps are rejected. The status explains when a jump is ignored and clears after a stable fix. Automated tests cover first fixes, ordinary and highway movement, sudden jumps and stale timestamps; physical GPS behavior still requires device testing.


## Heading-aware route matching

The route matcher can use a fresh smoothed GPS heading when vehicle speed is at least 7.2 km/h. It adds a bounded direction-mismatch penalty to candidate segment scores, helping choose the route leg that agrees with the vehicle's direction at crossings and overlapping geometry. The actual nearest lateral distance is tracked independently and remains the input to off-route detection. Missing, stale-for-this-fix or low-speed headings are ignored; heading is a tie-breaker rather than a replacement for GPS proximity. Automated tests cover a route crossing with opposing directions and verify that the lateral distance remains accurate.


## Speed- and maneuver-aware turn announcements

The first voice warning adapts to vehicle speed: 350 m below 40 km/h, 500 m from 40 to below 70 km/h, and 800 m from 70 km/h upward. Complex maneuvers (forks, merges, roundabouts, ramps, end-of-road maneuvers and sharp turns) receive an extended lead distance of 700 m at lower speeds or 1,100 m at higher speeds. The final warning remains 150 m for ordinary turns and moves to 220 m for complex maneuvers. Each warning stage is still announced only once per maneuver, and voice guidance can be disabled independently. Automated tests cover speed bands, complex maneuver classes and repeat suppression.


## Road caution warnings — first data-backed stage

The navigation UI now displays a caution line for OSRM maneuver modifiers explicitly marked `sharp left`, `sharp right` or `uturn`. This is a maneuver advisory, not a measured road-safety assessment. The current OSRM route response does not provide a complete per-segment set of OSM `incline`, `surface`, `smoothness` or `hazard` tags, and those tags are not consistently mapped for every road. Therefore the MVP does not infer that an untagged road is safe, does not invent steep-slope alerts, and does not label a road mountainous based only on visual assumptions. A future enrichment service can add those warnings only after route-correlated OSM metadata coverage, data freshness and matching accuracy are validated for each supported region.


## OSM road-characteristic enrichment — next design gate

Do not query public Overpass from every GPS update. If road-condition warnings are added, request enrichment only after a route is accepted (and again after rerouting), using a simplified route geometry and a bounded corridor. The enrichment adapter must be optional, time out quickly, cache by route/corridor and data version, and never block route display or turn guidance. A server-side proxy is preferred so query rate, caching, response size and provider fallback can be controlled; the browser must not depend directly on a public Overpass instance for continuous navigation.

The response contract should return route-correlated segments with source OSM element IDs, normalized tags, confidence/coverage metadata and retrieval timestamp. Only explicit, validated tags may produce a warning: for example, `surface`/`smoothness` for rough or poor surfaces and `incline` for a steep grade when its value can be parsed safely. Missing tags mean unknown, not safe. Do not infer a mountain road from terrain appearance or classify a curve as dangerous from sparse route geometry alone. Any warning must identify its basis and be dismissible/non-blocking. Before enabling it in a region, measure tag coverage across representative road classes and terrain, verify matching accuracy against routed geometry, and set conservative thresholds. Store coverage and freshness per region; do not treat one country's validation as proof for another. Public Overpass availability and usage policy must be reviewed; no paid service or always-on server is introduced without approval.


## Optional route road-enrichment adapter

The browser now supports an optional enrichment endpoint configured before the navigation script loads with `window.SANMARYNA_ROAD_ENRICHMENT_URL`. It is deliberately unset by default, so the MVP makes no extra external requests and existing routing/guidance works unchanged. When configured, the client sends one POST after a route is selected (including after a reroute), not on GPS ticks. The request contains a simplified route geometry (maximum 180 coordinates), a 60 m corridor request and a 12-warning cap. Requests time out after 4.5 seconds, are cancelled when a newer route is selected, and use a small in-memory route cache. Enrichment failure never blocks route display or navigation.

### Endpoint contract

Request JSON:
```json
{ "coordinates": [[19.8, 41.3], [19.81, 41.31]], "corridorMeters": 60, "maxWarnings": 12 }
```

Response JSON:
```json
{
  "warnings": [
    { "type": "surface", "value": "gravel", "fromMeters": 100, "toMeters": 450 },
    { "type": "smoothness", "value": "very_bad" },
    { "type": "incline", "value": "9%", "fromMeters": 1200, "toMeters": 1600 }
  ]
}
```

The client currently recognizes only a conservative allowlist: explicitly rough/unpaved OSM `surface` values, poor `smoothness` values, and numeric incline percentages with absolute grade of at least 8%. It ignores unknown tags, unknown values, malformed payloads and all unrecognized hazard labels. Warning text is created with DOM text nodes, not HTML. The endpoint must itself perform route-to-road matching, return only verified tags from identifiable OSM road elements, and avoid extrapolating across missing tags. Missing data means unknown, never safe. The endpoint is not yet deployed, and no steep-grade or surface warnings will appear until a validated service is configured. Public Overpass is not called directly by the browser.


### Self-hosted OSM road-enrichment service

A first implementation is available in `routing/enrichment/`:
- `build-road-data.sh` creates a region-specific road-tag extract from Geofabrik and verifies its checksum.
- `server.mjs` serves a local HTTP API and matches simplified route points to tagged road segments using an in-memory spatial index.
- Docker Compose binds the API to loopback; place it behind the existing HTTPS reverse proxy.
- Synthetic tests cover rough surfaces, smoothness, incline, no-match behavior, input limits and the HTTP contract.

The service is optional and is not enabled in the browser until `SANMARYNA_ROAD_ENRICHMENT_URL` is configured. Same-host deployment automation is now available: `deploy-road-enrichment.sh` builds and verifies the regional extract, recreates the local container and checks health; a systemd timer template supports weekly refresh. Warnings carry an OSM source element ID and match distance. The first real Albania extract, deployment, HTTPS proxy configuration and route-accuracy validation are still outstanding. See `routing/enrichment/README.md` for the procedure.

## Global geography and regional data architecture

The navigation client is country-agnostic. The map has no country boundary clamp; address search accepts valid coordinates anywhere on Earth. Optional search scoping is configuration-driven: `SANMARYNA_GEOCODING_COUNTRY_CODES`, `SANMARYNA_GEOCODING_VIEWBOX` and `SANMARYNA_GEOCODING_BOUNDED`. With these unset, geocoding is global. Place-catalogue coordinates are validated against global latitude/longitude limits rather than a country rectangle.

Routing and enrichment providers remain behind stable client adapters. Regional data coverage belongs in server-side configuration/metadata, not hardcoded client coordinates. For self-hosted OSRM, the generic builder accepts any Geofabrik region path and the same Compose service can load a named regional graph. A future routing gateway should select the regional backend using origin/destination coverage metadata, source-data timestamp and graph version. Cross-region trips need a connected larger graph or a routing engine/data build that explicitly supports cross-region connectivity; do not stitch independent route responses together as if they were continuous.

The first configured region may be Albania, but every new region must be onboarded through data/configuration, coverage validation and deployment—not a country-specific rewrite of navigation UI or geocoding logic.


## Multi-region routing gateway

A Node.js 20+ gateway is available in `routing/gateway/`. It preserves the OSRM-compatible client API, selects one regional graph covering all route coordinates, and refuses to stitch disconnected route responses.

- `validate-registry.mjs` and `registry.schema.json`: structural and strict production metadata validation.
- `/ready`: live nearest-point health probes for every enabled backend; `/health` remains process-only.
- Gateway watches its private configuration directory and applies valid atomic registry replacements in memory, without restarting.
- `promote-region.mjs`: checks a candidate backend's nearest endpoint and a real two-point route with turn-by-turn steps, saves a timestamped rollback copy, then atomically switches the region.
- Tests cover routing selection, registry validation, backend health, failed candidate routes and rollback preservation.

For deployment details see `routing/gateway/README.md`. Set `window.SANMARYNA_ROUTING_BASE_URL` to the gateway's HTTPS base URL before the navigation page loads. This remains deployment code, not an active service: no hosting, regional graph, DNS, TLS or private registry has been provisioned. Bounding boxes are coarse selection indexes; actual road coverage must be validated.
