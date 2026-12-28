import test from 'node:test';
import assert from 'node:assert/strict';
import { buildRoadIndex, enrichRoute, parseFeatureLine, createServer } from './server.mjs';

const feature = (properties, coordinates = [[19, 40], [19.01, 40]]) => ({
  type: 'Feature', properties: { '@id': properties['@id'] || 'way/42', ...properties }, geometry: { type: 'LineString', coordinates }
});
test('parses GeoJSON text sequence records', () => {
  const result = parseFeatureLine('\u001e{"type":"Feature","properties":{"surface":"gravel"},"geometry":{"type":"LineString","coordinates":[]}}');
  assert.equal(result.properties.surface, 'gravel');
});
test('matches nearby rough road and returns route-relative distance', () => {
  const index = buildRoadIndex([feature({ highway: 'track', surface: 'gravel' })]);
  const warnings = enrichRoute(index.index, [[19.002, 40.0001], [19.004, 40.0001], [19.006, 40.0001]]);
  assert.equal(warnings.length, 1);
  assert.equal(warnings[0].type, 'surface');
  assert.equal(warnings[0].value, 'gravel');
  assert.equal(warnings[0].sourceId, 'way/42');
  assert.ok(warnings[0].matchDistanceMeters >= 0);
  assert.ok(warnings[0].toMeters >= warnings[0].fromMeters);
});
test('normalizes numeric OSM IDs with their element type', () => {
  const index = buildRoadIndex([feature({ '@id': 123456, '@type': 'way', surface: 'gravel' })]);
  const warnings = enrichRoute(index.index, [[19.002, 40.0001], [19.004, 40.0001]]);
  assert.equal(warnings[0].sourceId, 'way/123456');
});
test('does not warn when no tagged road is within corridor', () => {
  const index = buildRoadIndex([feature({ surface: 'gravel' })]);
  assert.deepEqual(enrichRoute(index.index, [[19.002, 40.01], [19.004, 40.01]]), []);
});
test('does not borrow tags from a farther parallel road when nearest road is untagged', () => {
  const tagged = feature({ surface: 'gravel' }, [[19, 40], [19.01, 40]]);
  const nearest = feature({ '@id': 'way/99', highway: 'residential' }, [[19, 40.0002], [19.01, 40.0002]]);
  const index = buildRoadIndex([tagged, nearest]);
  assert.deepEqual(enrichRoute(index.index, [[19.002, 40.0002], [19.004, 40.0002]]), []);
});
test('returns incline and smoothness tags', () => {
  const index = buildRoadIndex([feature({ incline: '9%', smoothness: 'bad' })]);
  const warnings = enrichRoute(index.index, [[19.002, 40], [19.004, 40]]);
  assert.deepEqual(new Set(warnings.map(x => x.type)), new Set(['incline', 'smoothness']));
});
test('rejects oversized and invalid route input', () => {
  const index = buildRoadIndex([]);
  assert.throws(() => enrichRoute(index.index, Array.from({ length: 181 }, () => [19, 40])), /between 2 and 180/);
  assert.throws(() => enrichRoute(index.index, [[181, 40], [19, 40]]), /Invalid coordinate/);
});
test('health and enrichment HTTP endpoints work', async t => {
  const index = buildRoadIndex([feature({ surface: 'gravel' })]);
  const server = createServer(index, { metadata: { dataset: 'albania', dataBuiltAt: '2026-12-28T00:00:00Z' } });
  await new Promise(resolve => server.listen(0, '127.0.0.1', resolve));
  t.after(() => new Promise(resolve => server.close(resolve)));
  const base = 'http://127.0.0.1:' + server.address().port;
  const health = await fetch(base + '/health');
  assert.equal(health.status, 200);
  const healthPayload = await health.json();
  assert.equal(healthPayload.indexedSegments, 1);
  assert.equal(healthPayload.dataset, 'albania');
  assert.equal(healthPayload.dataBuiltAt, '2026-12-28T00:00:00Z');
  const response = await fetch(base + '/v1/enrich', {
    method: 'POST', headers: { 'Content-Type': 'application/json' },
    body: JSON.stringify({ coordinates: [[19.002, 40.0001], [19.004, 40.0001]], corridorMeters: 60 })
  });
  assert.equal(response.status, 200);
  const payload = await response.json();
  assert.equal(payload.warnings[0].value, 'gravel');
  assert.equal(payload.warnings[0].sourceId, 'way/42');
  assert.ok(payload.warnings[0].matchDistanceMeters >= 0);
});
