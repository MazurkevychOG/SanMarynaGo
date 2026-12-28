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
  extractFunction('measureRoutePosition') +
  '\nthis.routeMath = { haversine, measureRoutePosition };',
  context
);
const { haversine, measureRoutePosition } = context.routeMath;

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

console.log('Route progress tests passed');
