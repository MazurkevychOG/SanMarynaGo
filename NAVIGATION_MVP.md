# Navigation MVP — development branch

Branch: `feature/navigation-mvp` (created from `main`).

## Isolation
The first navigation prototype is a standalone page. It does not modify `index.html`, the existing map, audio guide, service worker, Supabase schema, or production Pages configuration.

## Prototype scope
- MapLibre GL JS map, initially centered on Albania and bounded to the country region.
- OpenStreetMap raster tiles with visible attribution.
- Current-position request and continuous foreground GPS updates.
- Place/address search constrained to Albania using Nominatim.
- Destination selection from search or map click.
- Driving route preview with distance and estimated duration using the public OSRM demo endpoint.
- Responsive dark UI for desktop and mobile browsers.

## Important free-service limitations
- Public OSM tile servers are community infrastructure, not an unlimited free tile CDN. Do not bulk-download tiles or use this endpoint for offline packages. Before public launch, select a compliant tile host or self-host tiles.
- Nominatim public service has a strict usage policy and is suitable only for low-volume development/testing, not unrestricted production autocomplete.
- The public OSRM demo server has no production SLA and this prototype only requests driving routes. Walking mode is displayed as planned but is not falsely presented as implemented.
- The current prototype is foreground web GPS only. Reliable background navigation while the phone is locked requires native platform work and device testing.

## Next implementation stages
1. Validate map rendering, GPS permissions, search and driving route on desktop/iOS/Android.
2. Add a routing-provider adapter and connect a self-hosted/open routing service for production use.
3. Add turn-by-turn instructions, rerouting, and speed/ETA display.
4. Integrate existing SanMarynaGO place cards and Audio Guide without duplicating audio playback logic.
5. Design regional offline map packages and local routing with a lawful data distribution strategy.
6. Add native iOS/Android wrappers or native apps for dependable background GPS and locked-screen behavior.

## Preview
Open `navigation.html` from this branch in a static preview environment. GitHub Pages production settings remain unchanged, so this branch is not automatically published at the existing production URL.
