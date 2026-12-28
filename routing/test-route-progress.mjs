import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';
import vm from 'node:vm';

const html = readFileSync(new URL('../navigation.html', import.meta.url), 'utf8');

function extractFunction(name) {
  const start = html.indexOf('function ' + name + '(');
  assert.notEqual(start, -1, 'Missing function: ' + name);
  const open = html.indexOf('{', start);
  let depth = 0;
  for (let i = open; i < html.length; i++) {
    if (html[i] === '{') depth++;
    if (html[i] === '}') {
      depth--;
      if (depth === 0) return html.slice(start, i + 1);
    }
  }
  throw new Error('Unclosed function: ' + name);
}

const context = vm.createContext({});
vm.runInContext(
  extractFunction('haversine') + '\n' +
  extractFunction('bearingBetween') + '\n' +
  extractFunction('headingDifference') + '\n' +
  extractFunction('measureRoutePosition') +
  '\nthis.headingDifference = headingDifference; this.routeMath = { haversine, measureRoutePosition };',
  context
);
const { haversine, measureRoutePosition } = context.routeMath;
const headingDifference = context.headingDifference;

const coordinates = [[19.8, 41.3], [19.81, 41.3], [19.82, 41.3]];
const segmentLengths = coordinates.slice(0, -1).map((point, i) => haversine(point, coordinates[i + 1]));
const cumulativeLengths = [0];
for (const length of segmentLengths) cumulativeLengths.push(cumulativeLengths.at(-1) + length);
const total = cumulativeLengths.at(-1);

const quarter = measureRoutePosition([19.805, 41.3], coordinates, segmentLengths, cumulativeLengths);
assert.ok(quarter.nearestMeters < 1, 'Point on route should be within 1 m');
assert.ok(Math.abs(quarter.alongMeters / total - 0.25) < 0.02, 'Quarter point should report about 25% progress');

const middle = measureRoutePosition([19.81, 41.3001], coordinates, segmentLengths, cumulativeLengths);
assert.ok(middle.nearestMeters < 12, 'Point just off route should report its lateral distance');
assert.ok(Math.abs(middle.alongMeters / total - 0.5) < 0.02, 'Middle point should report about 50% progress');

const offRoute = measureRoutePosition([19.81, 41.31], coordinates, segmentLengths, cumulativeLengths);
assert.ok(offRoute.nearestMeters > 1000, 'Clearly off-route point should be detected');
assert.ok(offRoute.alongMeters >= 0 && offRoute.alongMeters <= total, 'Progress must stay within route bounds');
 
// A later parallel segment must not steal the GPS match before the vehicle
// has plausibly progressed along the intervening route.
const loopCoordinates = [[19.8, 41.3], [19.801, 41.3], [19.801, 41.3001], [19.8, 41.3001]];
const loopLengths = loopCoordinates.slice(0, -1).map((point, i) => haversine(point, loopCoordinates[i + 1]));
const loopCumulative = [0];
for (const length of loopLengths) loopCumulative.push(loopCumulative.at(-1) + length);
const laterParallelLeg = measureRoutePosition([19.8005, 41.3001], loopCoordinates, loopLengths, loopCumulative, 0, 60);
assert.ok(laterParallelLeg.alongMeters <= 60, 'Bounded matching must not jump to a distant parallel leg');
assert.ok(laterParallelLeg.nearestMeters > 8, 'Bounded matching should prefer the plausible earlier route section');
const allowedLaterLeg = measureRoutePosition([19.8005, 41.3001], loopCoordinates, loopLengths, loopCumulative, 120, 190);
assert.ok(allowedLaterLeg.nearestMeters < 1, 'Matching should accept the parallel leg once progress reaches it');

// At a route crossing, use reliable direction of travel to distinguish
// overlapping route sections without changing the measured lateral distance.
const crossingCoordinates = [[19.8, 41.3], [19.801, 41.3], [19.801, 41.301], [19.8, 41.301], [19.8, 41.3], [19.799, 41.3]];
const crossingLengths = crossingCoordinates.slice(0, -1).map((point, i) => haversine(point, crossingCoordinates[i + 1]));
const crossingCumulative = [0];
for (const length of crossingLengths) crossingCumulative.push(crossingCumulative.at(-1) + length);
const ambiguousWithoutHeading = measureRoutePosition([19.8, 41.3], crossingCoordinates, crossingLengths, crossingCumulative);
const resolvedByHeading = measureRoutePosition([19.8, 41.3], crossingCoordinates, crossingLengths, crossingCumulative, 0, Infinity, 270);
assert.ok(ambiguousWithoutHeading.alongMeters < 1, 'Without a heading, retain the earliest equally close route segment');
assert.ok(resolvedByHeading.alongMeters > crossingCumulative.at(-1) * 0.8, 'A westbound heading should select the westbound segment at the crossing');
assert.ok(resolvedByHeading.nearestMeters < 1, 'Heading-aware matching must preserve the true nearest-distance measurement');
assert.ok(headingDifference(350, 10) < 21, 'Heading difference must use the short turn across north');


vm.runInContext(
  extractFunction('isGpsFixUsable') + '\n' +
  extractFunction('getRoadHazardWarning') + '\n' +
  extractFunction('getAnnouncementLeadDistance') + '\n' +
  extractFunction('getAnnouncementFinalDistance') + '\n' +
  extractFunction('getAnnouncementStage') + '\n' +
  extractFunction('usableHeading') + '\n' +
  extractFunction('smoothHeading') +
  '\nthis.roadHazardWarning = getRoadHazardWarning; this.announcementStage = getAnnouncementStage; this.announcementLeadDistance = getAnnouncementLeadDistance; this.announcementFinalDistance = getAnnouncementFinalDistance; this.gpsFixUsable = isGpsFixUsable; this.headingMath = { usableHeading, smoothHeading };',
  context
);
const isGpsFixUsable = context.gpsFixUsable;
const getRoadHazardWarning = context.roadHazardWarning;
const getAnnouncementStage = context.announcementStage;
const getAnnouncementLeadDistance = context.announcementLeadDistance;
const getAnnouncementFinalDistance = context.announcementFinalDistance;
const { usableHeading, smoothHeading } = context.headingMath;
assert.equal(isGpsFixUsable(5), true, 'Accept a precise GPS fix');
assert.equal(isGpsFixUsable(75), true, 'Accept a GPS fix at the quality limit');
assert.equal(isGpsFixUsable(76), false, 'Reject low-quality GPS fixes for guidance');
assert.equal(isGpsFixUsable(Infinity), false, 'Reject unknown GPS accuracy');
assert.equal(getRoadHazardWarning({maneuver:{modifier:'sharp right'}}), 'Caution · sharp turn ahead', 'Warn before a sharp turn');
assert.equal(getRoadHazardWarning({maneuver:{modifier:'sharp left'}}), 'Caution · sharp turn ahead', 'Warn before a sharp left turn');
assert.equal(getRoadHazardWarning({maneuver:{modifier:'uturn'}}), 'Caution · tight U-turn ahead', 'Warn before a U-turn');
assert.equal(getRoadHazardWarning({maneuver:{modifier:'right'}}), '', 'Do not warn for an ordinary turn');
assert.equal(getRoadHazardWarning({maneuver:{}}), '', 'Do not warn when turn severity is unknown');
assert.equal(getAnnouncementLeadDistance(25), 350, 'Use a shorter lead distance at low speed');
assert.equal(getAnnouncementLeadDistance(45), 500, 'Use the standard lead distance at medium speed');
assert.equal(getAnnouncementLeadDistance(85), 800, 'Give more advance warning at higher speeds');
assert.equal(getAnnouncementLeadDistance(70), 800, 'Use the extended warning at the high-speed threshold');
assert.equal(getAnnouncementLeadDistance(45, 'roundabout'), 700, 'Give complex roundabouts more preparation time');
assert.equal(getAnnouncementLeadDistance(85, 'fork'), 1100, 'Give high-speed forks the longest preparation time');
assert.equal(getAnnouncementLeadDistance(45, 'turn', 'sharp right'), 700, 'Treat sharp turns as complex maneuvers');
assert.equal(getAnnouncementFinalDistance('turn'), 150, 'Keep the standard final warning for ordinary turns');
assert.equal(getAnnouncementFinalDistance('roundabout'), 220, 'Warn closer to complex maneuvers');
assert.equal(getAnnouncementStage(801, 0, 70), 0, 'Do not announce before the high-speed lead threshold');
assert.equal(getAnnouncementStage(500, 0, 70), 1, 'Announce at the exact high-speed lead distance');
assert.equal(getAnnouncementStage(700, 0, 45), 0, 'Do not announce too early at medium speeds');
assert.equal(getAnnouncementStage(450, 0, 45), 1, 'Announce the first warning at 500 m');
assert.equal(getAnnouncementStage(300, 0, 25), 1, 'Announce at the low-speed lead threshold');
assert.equal(getAnnouncementStage(700, 0, 45, 'roundabout'), 1, 'Use the longer lead for a roundabout');
assert.equal(getAnnouncementStage(180, 1, 45, 'roundabout'), 2, 'Use the extended final warning for a roundabout');
assert.equal(getAnnouncementStage(700, 0, 85), 1, 'Announce earlier at high speed');
assert.equal(getAnnouncementStage(400, 1, 45), 0, 'Do not repeat the first warning');
assert.equal(getAnnouncementStage(120, 1, 85), 2, 'Announce the final warning at 150 m');
assert.equal(getAnnouncementStage(80, 2, 85), 0, 'Do not repeat the final warning');

assert.equal(usableHeading(90, 3), 90, 'Use GPS heading when moving');
assert.equal(usableHeading(90, 1), null, 'Ignore heading while nearly stationary');
assert.equal(usableHeading(null, 5), null, 'Ignore unavailable heading');
assert.equal(smoothHeading(350, 10), 355, 'Smooth heading across north using the short angular direction');
assert.equal(smoothHeading(10, 350), 5, 'Smooth heading across north in reverse');
assert.equal(smoothHeading(null, 45), 45, 'Initialize heading from first valid sample');


vm.runInContext(
  extractFunction('getRouteChoiceMetrics') + '\nthis.routeChoiceMetrics = getRouteChoiceMetrics;',
  context
);
const getRouteChoiceMetrics = context.routeChoiceMetrics;
assert.deepEqual(
  JSON.parse(JSON.stringify(getRouteChoiceMetrics({ distance: 12500, duration: 900 }, 900))),
  { distanceKm: 12.5, durationMinutes: 15, deltaSeconds: 0, isFastest: true },
  'Fastest alternative should be marked and summarized'
);
assert.deepEqual(
  JSON.parse(JSON.stringify(getRouteChoiceMetrics({ distance: 14800, duration: 1025 }, 900))),
  { distanceKm: 14.8, durationMinutes: 17, deltaSeconds: 125, isFastest: false },
  'Longer alternative should show its distance, rounded ETA and time difference'
);


vm.runInContext(
  extractFunction('normalizeGeocoderResults') + '\nthis.normalizeGeocoderResults = normalizeGeocoderResults;',
  context
);
const normalizeGeocoderResults = context.normalizeGeocoderResults;
const geocoderResults = normalizeGeocoderResults([
  { lat: '41.3275', lon: '19.8187', display_name: 'Tirana, Albania' },
  { lat: '48.8566', lon: '2.3522', display_name: 'Paris, France' },
  { lat: '-33.8688', lon: '151.2093', display_name: 'Sydney, Australia' },
  { lat: '41.3', lon: '19.8', display_name: '  ' },
  { lat: 'not-a-number', lon: '19.8', display_name: 'Invalid coordinates' },
  { lat: '40.7', lon: '19.9', display_name: 'Vlore, Albania' }
]);
assert.equal(geocoderResults.length, 4, 'Accept valid named results from different world regions');
assert.equal(geocoderResults[0].display_name, 'Tirana, Albania');
assert.equal(geocoderResults[1].lon, 2.3522);
assert.equal(geocoderResults[2].lat, -33.8688);
assert.equal(geocoderResults[3].display_name, 'Vlore, Albania');
assert.deepEqual(
  JSON.parse(JSON.stringify(normalizeGeocoderResults(null))),
  [],
  'Malformed geocoder payloads should safely produce no results'
);


vm.runInContext(
  extractFunction('haversine') + '\n' +
  extractFunction('isPlausibleGpsMovement') +
  '\nthis.isPlausibleGpsMovement = isPlausibleGpsMovement;',
  context
);
const isPlausibleGpsMovement = context.isPlausibleGpsMovement;
assert.equal(isPlausibleGpsMovement(null, [19.8, 41.3], 1000, 0, 20), true, 'Accept the first usable GPS fix without a previous position');
assert.equal(isPlausibleGpsMovement([19.8, 41.3], [19.8005, 41.3], 3000, 35, 20), true, 'Accept plausible movement at ordinary road speed');
assert.equal(isPlausibleGpsMovement([19.8, 41.3], [19.81, 41.3], 3000, 35, 20), false, 'Reject a sudden GPS teleport at ordinary road speed');
assert.equal(isPlausibleGpsMovement([19.8, 41.3], [19.8009, 41.3], 3000, 100, 20), true, 'Allow plausible movement at highway speed');
assert.equal(isPlausibleGpsMovement([19.8, 41.3], [19.8001, 41.3], 0, 35, 20), false, 'Reject duplicate or out-of-order GPS timestamps');
assert.equal(isPlausibleGpsMovement([19.8, 41.3], [19.8005, 41.3], 60000, 35, 20), true, 'Cap stale-fix elapsed time so a long gap does not permit an unlimited jump');


vm.runInContext(
  extractFunction('simplifyRouteForEnrichment') + '\n' +
  extractFunction('normalizeRoadEnrichment') +
  '\nthis.simplifyRouteForEnrichment = simplifyRouteForEnrichment; this.normalizeRoadEnrichment = normalizeRoadEnrichment;',
  context
);
const simplifyRouteForEnrichment = context.simplifyRouteForEnrichment;
const normalizeRoadEnrichment = context.normalizeRoadEnrichment;
const denseRoute = Array.from({ length: 1000 }, (_, i) => [19 + i / 10000, 41 + i / 10000]);
const simplifiedRoute = simplifyRouteForEnrichment(denseRoute);
assert.ok(simplifiedRoute.length <= 180, 'Road enrichment requests must cap route geometry size');
assert.deepEqual(JSON.parse(JSON.stringify(simplifiedRoute[0])), denseRoute[0], 'Keep the route start when simplifying');
assert.deepEqual(JSON.parse(JSON.stringify(simplifiedRoute.at(-1))), denseRoute.at(-1), 'Keep the route destination when simplifying');
assert.deepEqual(JSON.parse(JSON.stringify(simplifyRouteForEnrichment([[19.8, 41.3]]))), [], 'Reject route geometry without a segment');
const verifiedWarnings = normalizeRoadEnrichment({ warnings: [
  { type: 'surface', value: 'gravel', fromMeters: 100, toMeters: 450 },
  { type: 'smoothness', value: 'very_bad' },
  { type: 'incline', value: '9%' },
  { type: 'incline', value: '-8.5%' },
  { type: 'incline', value: '7%' },
  { type: 'surface', value: 'asphalt' },
  { type: 'hazard', value: 'unknown-danger' },
  { type: 'surface', value: '<img src=x onerror=alert(1)>' }
] });
assert.equal(verifiedWarnings.length, 4, 'Only explicitly recognized rough surfaces and steep grades should become warnings');
assert.equal(verifiedWarnings[0].label, 'Rough or unpaved surface');
assert.equal(verifiedWarnings[1].label, 'Poor road surface condition');
assert.equal(verifiedWarnings[2].label, 'Steep road grade');
assert.equal(verifiedWarnings[3].value, '-8.5%');
assert.deepEqual(JSON.parse(JSON.stringify(normalizeRoadEnrichment({ warnings: 'invalid' }))), [], 'Malformed enrichment payloads should be ignored');

console.log('Route progress, GPS quality and movement, voice guidance, route alternatives, geocoder and road enrichment tests passed');
