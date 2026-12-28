#!/usr/bin/env node
import fs from 'node:fs';
import process from 'node:process';

const usage = () => {
  console.error('Usage: validate-coverage-suite.mjs --validate-only SUITE.json | BASE_URL SUITE.json');
  process.exit(2);
};
const fail = (message) => { throw new Error(message); };
const parseCoordinate = (value, label) => {
  if (typeof value !== 'string' || !/^-?(?:\d+(?:\.\d+)?|\.\d+),-?(?:\d+(?:\.\d+)?|\.\d+)$/.test(value)) fail(label + ' must be "longitude,latitude".');
  const [lon, lat] = value.split(',').map(Number);
  if (!Number.isFinite(lon) || !Number.isFinite(lat) || lon < -180 || lon > 180 || lat < -90 || lat > 90) fail(label + ' is outside valid coordinate ranges.');
  return { lon, lat };
};
function loadSuite(file) {
  let parsed;
  try { parsed = JSON.parse(fs.readFileSync(file, 'utf8')); } catch { fail('Coverage suite is not valid JSON.'); }
  const routes = Array.isArray(parsed) ? parsed : parsed?.routes;
  if (!Array.isArray(routes) || routes.length < 3) fail('Coverage suite must contain at least 3 representative route tests.');
  const allowedTypes = ['urban','rural','inter-settlement','edge','cross-region'];
  const requiredTypes = Array.isArray(parsed?.requiredTypes) ? parsed.requiredTypes : ['urban','rural','inter-settlement'];
  if (requiredTypes.length < 3 || new Set(requiredTypes).size !== requiredTypes.length ||
      requiredTypes.some(type => !allowedTypes.includes(type)) ||
      !['urban','rural','inter-settlement'].every(type => requiredTypes.includes(type))) {
    fail('requiredTypes must include urban, rural and inter-settlement; optional types: edge, cross-region.');
  }
  const ids = new Set();
  const pairs = new Set();
  for (const [index, route] of routes.entries()) {
    if (!route || typeof route !== 'object' || typeof route.id !== 'string' || !/^[A-Za-z0-9_-]{1,64}$/.test(route.id)) fail('Route test #' + (index + 1) + ' needs a valid id.');
    if (ids.has(route.id)) fail('Duplicate route test id: ' + route.id);
    ids.add(route.id);
    if (!allowedTypes.includes(route.type)) fail(route.id + '.type must be one of: ' + allowedTypes.join(', '));
    const origin = parseCoordinate(route.origin, route.id + '.origin');
    const destination = parseCoordinate(route.destination, route.id + '.destination');
    const pair = [origin.lon, origin.lat, destination.lon, destination.lat].join(',');
    if (pairs.has(pair)) fail('Duplicate route coordinate pair: ' + route.id);
    pairs.add(pair);
  }
  const actualTypes = new Set(routes.map(route => route.type));
  const missingTypes = requiredTypes.filter(type => !actualTypes.has(type));
  if (missingTypes.length) fail('Coverage suite is missing required corridor types: ' + missingTypes.join(', '));
  return {routes, requiredTypes};
}
if (process.argv[2] === '--validate-only') {
  if (process.argv.length !== 4) usage();
  try { const suite = loadSuite(process.argv[3]); console.log(JSON.stringify({status:'valid',testCount:suite.routes.length,requiredTypes:suite.requiredTypes})); }
  catch (error) { console.error(error.message); process.exit(2); }
} else {
  if (process.argv.length !== 4) usage();
  const baseUrl = process.argv[2].replace(/\/$/, '');
  if (!/^https?:\/\//.test(baseUrl)) { console.error('BASE_URL must use HTTP or HTTPS.'); process.exit(2); }
  const maxSnapDistance = Number(process.env.OSRM_MAX_SNAP_DISTANCE_METERS || 250);
  if (!Number.isFinite(maxSnapDistance) || maxSnapDistance < 0) { console.error('Invalid OSRM_MAX_SNAP_DISTANCE_METERS.'); process.exit(2); }
  try {
    const suite = loadSuite(process.argv[3]);
    const results = [];
    const routes = suite.routes;
    for (const test of routes) {
      const url = baseUrl + '/route/v1/driving/' + test.origin + ';' + test.destination + '?overview=false&steps=true';
      const response = await fetch(url, {signal: AbortSignal.timeout(45000)});
      if (!response.ok) fail(test.id + ': HTTP ' + response.status);
      const body = await response.json();
      if (body.code !== 'Ok' || !Array.isArray(body.routes) || !body.routes.length) fail(test.id + ': OSRM did not find a route (' + (body.code || 'invalid response') + ').');
      const route = body.routes[0];
      const steps = route.legs?.flatMap(leg => leg.steps || []) || [];
      if (!(Number.isFinite(route.distance) && route.distance > 0 && Number.isFinite(route.duration) && route.duration > 0 && steps.length > 0)) fail(test.id + ': route has invalid distance, duration or turn-by-turn steps.');
      const waypoints = body.waypoints || [];
      if (waypoints.length !== 2 || waypoints.some(point => !Number.isFinite(point.distance) || point.distance > maxSnapDistance)) fail(test.id + ': a route endpoint snapped more than ' + maxSnapDistance + ' m from its requested coordinate.');
      results.push({id:test.id,type:test.type,origin:test.origin,destination:test.destination,distanceMeters:Math.round(route.distance),durationSeconds:Math.round(route.duration),stepCount:steps.length,maxSnapDistanceMeters:Math.round(Math.max(...waypoints.map(point=>point.distance)))});
      console.error('PASS ' + test.id + ': ' + Math.round(route.distance) + ' m, ' + steps.length + ' steps.');
    }
    const output = {status:'passed',testCount:results.length,requiredTypes:suite.requiredTypes,coveredTypes:[...new Set(results.map(result=>result.type))].sort(),checkedAt:new Date().toISOString(),maxSnapDistanceMeters:maxSnapDistance,results};
    console.log(JSON.stringify(output));
  } catch (error) {
    console.error(error.message || String(error));
    process.exit(1);
  }
}
