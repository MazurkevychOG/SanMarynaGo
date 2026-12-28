import test from 'node:test';
import assert from 'node:assert/strict';
import { validateRegionInputs } from './validate-region-input.mjs';

const bounds = '18,39.5,21.2,42.8';

test('accepts health and route points inside a regional bounding box', () => {
  const result = validateRegionInputs({
    bounds, health: '19.49,40.46', origin: '19.49,40.46', destination: '19.5,40.47'
  });
  assert.deepEqual(result.origin, [19.49, 40.46]);
});

test('rejects malformed and out-of-range coordinates', () => {
  assert.throws(() => validateRegionInputs({
    bounds, health: '181,40', origin: '19.49,40.46', destination: '19.5,40.47'
  }), /valid longitude\/latitude/);
});

test('rejects route endpoints outside the selected region bounds', () => {
  assert.throws(() => validateRegionInputs({
    bounds, health: '19.49,40.46', origin: '19.49,40.46', destination: '22,40.47'
  }), /inside BOUNDS/);
});

test('supports bounding boxes crossing the antimeridian', () => {
  const result = validateRegionInputs({
    bounds: '170,-20,-170,20', health: '179,0', origin: '179,1', destination: '-179,1'
  });
  assert.deepEqual(result.destination, [-179, 1]);
});
