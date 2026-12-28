import test from 'node:test';
import assert from 'node:assert/strict';
import { validateRouteCoordinates } from './validate-route-coordinates.mjs';

test('accepts two valid longitude/latitude pairs', () => {
  assert.deepEqual(validateRouteCoordinates('19.49,40.46;19.5,40.47'), [
    [19.49, 40.46], [19.5, 40.47]
  ]);
});

test('rejects missing or extra route points', () => {
  assert.throws(() => validateRouteCoordinates('19.49,40.46'), /OSRM_TEST_COORDINATES/);
  assert.throws(() => validateRouteCoordinates('19.49,40.46;19.5,40.47;20,41'), /OSRM_TEST_COORDINATES/);
});

test('rejects malformed and non-numeric coordinates', () => {
  assert.throws(() => validateRouteCoordinates('north,40.46;19.5,40.47'), /numbers/);
  assert.throws(() => validateRouteCoordinates('19.49;19.5,40.47'), /numbers/);
});

test('rejects longitude and latitude outside geographic ranges', () => {
  assert.throws(() => validateRouteCoordinates('181,40;19.5,40.47'), /valid longitude\/latitude/);
  assert.throws(() => validateRouteCoordinates('19.49,91;19.5,40.47'), /valid longitude\/latitude/);
});

test('accepts boundary coordinates', () => {
  assert.deepEqual(validateRouteCoordinates('-180,-90;180,90'), [[-180, -90], [180, 90]]);
});
