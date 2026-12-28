import test from 'node:test';
import assert from 'node:assert/strict';
import { validateRegistry } from './validate-registry.mjs';

const empty = { regions: [], crossRegion: null };
const productionRegion = {
  id: 'region-one',
  baseUrl: 'https://router.example.net',
  bounds: [10, 40, 20, 50],
  enabled: true,
  dataSource: 'geofabrik',
  dataRegionPath: 'europe/example-latest.osm.pbf',
  osmDataTimestamp: '2026-12-01T00:00:00Z',
  graphVersion: 'osrm-mld-2026-12-01',
  graphBuiltAt: '2026-12-02T10:00:00Z',
  coverageStatus: 'validated',
  healthCheckCoordinate: [13, 43],
  smokeTest: { status: 'passed', checkedAt: '2026-12-02T11:00:00Z', coordinate: [13, 43] }
};

test('empty starter registry passes strict validation but warns that routing is not configured', () => {
  const result = validateRegistry(empty, { strict: true });
  assert.deepEqual(result.errors, []);
  assert.ok(result.warnings.some(value => value.includes('No enabled routing backends')));
});

test('complete production metadata passes strict validation', () => {
  assert.deepEqual(validateRegistry({ regions: [productionRegion], crossRegion: null }, { strict: true }).errors, []);
});

test('duplicate IDs are rejected across regional and cross-region backends', () => {
  const result = validateRegistry({ regions: [productionRegion], crossRegion: { ...productionRegion } });
  assert.ok(result.errors.some(value => value.includes('Duplicate backend id')));
});

test('non-HTTPS and credential-bearing backend URLs are rejected', () => {
  for (const baseUrl of ['http://router.test', 'https://user:pass@router.test']) {
    const result = validateRegistry({ regions: [{ ...productionRegion, baseUrl }] });
    assert.ok(result.errors.some(value => value.includes('baseUrl')));
  }
});

test('invalid bounds and out-of-bounds smoke-test coordinates are rejected', () => {
  const badBounds = validateRegistry({ regions: [{ ...productionRegion, bounds: [10, 60, 20, 40] }] });
  assert.ok(badBounds.errors.some(value => value.includes('bounds')));
  const badSmoke = validateRegistry({ regions: [{ ...productionRegion, smokeTest: { ...productionRegion.smokeTest, coordinate: [30, 43] } }] });
  assert.ok(badSmoke.errors.some(value => value.includes('inside backend bounds')));
});

test('health check coordinate must be inside backend bounds', () => {
  const result = validateRegistry({ regions: [{ ...productionRegion, healthCheckCoordinate: [30, 43] }] });
  assert.ok(result.errors.some(value => value.includes('healthCheckCoordinate must be inside backend bounds')));
});

test('development mode warns on missing production metadata while strict mode fails', () => {
  const minimal = { regions: [{ id: 'region-one', baseUrl: 'https://router.test', bounds: [10, 40, 20, 50] }] };
  assert.equal(validateRegistry(minimal).errors.length, 0);
  assert.ok(validateRegistry(minimal).warnings.length > 0);
  assert.ok(validateRegistry(minimal, { strict: true }).errors.length > 0);
});

test('disabled placeholder entries do not block strict validation', () => {
  const result = validateRegistry({ regions: [{ id: 'disabled-region', baseUrl: 'https://router.example', bounds: [0, 0, 1, 1], enabled: false }] }, { strict: true });
  assert.deepEqual(result.errors, []);
});
