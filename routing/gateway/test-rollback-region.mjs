import test from 'node:test';
import assert from 'node:assert/strict';
import { mkdtemp, readFile, writeFile, rm, symlink } from 'node:fs/promises';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import { rollbackRegion } from './rollback-region.mjs';

const previous = {
  id: 'region-a', baseUrl: 'https://old-router.example.net', bounds: [10, 40, 20, 50], enabled: true,
  dataSource: 'geofabrik', dataRegionPath: 'europe/region-a',
  osmDataTimestamp: '2026-12-01T00:00:00Z', graphVersion: 'old-graph', graphBuiltAt: '2026-12-02T00:00:00Z',
  coverageStatus: 'validated', healthCheckCoordinate: [13, 43],
  smokeTest: { status: 'passed', checkedAt: '2026-12-02T00:00:00Z', coordinate: [13, 43] }
};
const current = { ...previous, baseUrl: 'https://new-router.example.net', graphVersion: 'new-graph' };
const healthyFetch = async url => new URL(url).pathname.startsWith('/nearest/')
  ? new Response(JSON.stringify({ code: 'Ok', waypoints: [{ location: [13, 43] }] }))
  : new Response(JSON.stringify({ code: 'Ok', routes: [{ distance: 900, duration: 90, legs: [{ steps: [{ name: 'Road' }] }] }] }));

test('rolls back a region only after previous backend health and route checks', async () => {
  const dir = await mkdtemp(join(tmpdir(), 'smg-rollback-'));
  const registryPath = join(dir, 'regions.json');
  const backupPath = join(dir, 'regions.backup.json');
  try {
    await writeFile(registryPath, JSON.stringify({ regions: [current], crossRegion: null }));
    await writeFile(backupPath, JSON.stringify({ regions: [previous], crossRegion: null }));
    const result = await rollbackRegion({ registryPath, backupPath, regionId: 'region-a', routeCoordinates: '13,43;13.5,43.5', fetchImpl: healthyFetch });
    const saved = JSON.parse(await readFile(registryPath, 'utf8'));
    assert.equal(saved.regions[0].baseUrl, previous.baseUrl);
    assert.equal(saved.regions[0].graphVersion, previous.graphVersion);
    assert.equal(result.id, 'region-a');
    const safetyBackup = JSON.parse(await readFile(result.backupPath, 'utf8'));
    assert.equal(safetyBackup.regions[0].baseUrl, current.baseUrl);
  } finally { await rm(dir, { recursive: true, force: true }); }
});

test('leaves current registry unchanged when previous backend route test fails', async () => {
  const dir = await mkdtemp(join(tmpdir(), 'smg-rollback-fail-'));
  const registryPath = join(dir, 'regions.json');
  const backupPath = join(dir, 'regions.backup.json');
  try {
    const initial = { regions: [current], crossRegion: null };
    await writeFile(registryPath, JSON.stringify(initial));
    await writeFile(backupPath, JSON.stringify({ regions: [previous], crossRegion: null }));
    await assert.rejects(rollbackRegion({
      registryPath, backupPath, regionId: 'region-a', routeCoordinates: '13,43;13.5,43.5',
      fetchImpl: async url => new URL(url).pathname.startsWith('/nearest/')
        ? new Response(JSON.stringify({ code: 'Ok', waypoints: [{}] }))
        : new Response(JSON.stringify({ code: 'NoRoute', routes: [] }))
    }), /valid driving route/);
    assert.deepEqual(JSON.parse(await readFile(registryPath, 'utf8')), initial);
  } finally { await rm(dir, { recursive: true, force: true }); }
});

test('rejects a backup without the requested region', async () => {
  const dir = await mkdtemp(join(tmpdir(), 'smg-rollback-missing-'));
  const registryPath = join(dir, 'regions.json');
  const backupPath = join(dir, 'regions.backup.json');
  try {
    await writeFile(registryPath, JSON.stringify({ regions: [current], crossRegion: null }));
    await writeFile(backupPath, JSON.stringify({ regions: [] }));
    await assert.rejects(rollbackRegion({ registryPath, backupPath, regionId: 'region-a', routeCoordinates: '13,43;13.5,43.5', fetchImpl: healthyFetch }), /does not contain region/);
  } finally { await rm(dir, { recursive: true, force: true }); }
});

test('refuses a rollback backup symbolic link', async () => {
  const dir = await mkdtemp(join(tmpdir(), 'smg-rollback-symlink-'));
  const registryPath = join(dir, 'regions.json');
  const backupPath = join(dir, 'regions.backup.json');
  const targetPath = join(dir, 'external.json');
  try {
    await writeFile(registryPath, JSON.stringify({ regions: [current], crossRegion: null }));
    await writeFile(targetPath, JSON.stringify({ regions: [previous], crossRegion: null }));
    await symlink(targetPath, backupPath);
    await assert.rejects(rollbackRegion({ registryPath, backupPath, regionId: 'region-a', routeCoordinates: '13,43;13.5,43.5', fetchImpl: healthyFetch }), /not a symbolic link/);
    assert.equal(JSON.parse(await readFile(registryPath, 'utf8')).regions[0].baseUrl, current.baseUrl);
  } finally { await rm(dir, { recursive: true, force: true }); }
});

test('rejects a structurally incomplete rollback snapshot', async () => {
  const dir = await mkdtemp(join(tmpdir(), 'smg-rollback-invalid-'));
  const registryPath = join(dir, 'regions.json');
  const backupPath = join(dir, 'regions.backup.json');
  try {
    await writeFile(registryPath, JSON.stringify({ regions: [current], crossRegion: null }));
    await writeFile(backupPath, JSON.stringify({ regions: [{ ...previous, coverageStatus: 'unverified' }] }));
    await assert.rejects(rollbackRegion({ registryPath, backupPath, regionId: 'region-a', routeCoordinates: '13,43;13.5,43.5', fetchImpl: healthyFetch }), /strict registry validation/);
    assert.equal(JSON.parse(await readFile(registryPath, 'utf8')).regions[0].baseUrl, current.baseUrl);
  } finally { await rm(dir, { recursive: true, force: true }); }
});

test('rolls back cross-region backend after live health and route checks', async () => {
  const dir = await mkdtemp(join(tmpdir(), 'smg-rollback-cross-'));
  const registryPath = join(dir, 'regions.json');
  const backupPath = join(dir, 'regions.backup.json');
  const oldCross = { ...previous, id: 'global-cross', baseUrl: 'https://old-cross.example.net', graphVersion: 'cross-old' };
  const currentCross = { ...oldCross, baseUrl: 'https://new-cross.example.net', graphVersion: 'cross-new' };
  try {
    await writeFile(registryPath, JSON.stringify({ regions: [current], crossRegion: currentCross }));
    await writeFile(backupPath, JSON.stringify({ regions: [previous], crossRegion: oldCross }));
    const result = await rollbackRegion({ registryPath, backupPath, regionId: 'global-cross', routeCoordinates: '13,43;13.5,43.5', target: 'crossRegion', fetchImpl: healthyFetch });
    const saved = JSON.parse(await readFile(registryPath, 'utf8'));
    assert.equal(saved.crossRegion.baseUrl, oldCross.baseUrl);
    assert.equal(saved.crossRegion.graphVersion, oldCross.graphVersion);
    assert.equal(saved.regions[0].baseUrl, current.baseUrl);
    assert.equal(result.target, 'crossRegion');
    assert.equal(JSON.parse(await readFile(result.backupPath, 'utf8')).crossRegion.baseUrl, currentCross.baseUrl);
  } finally { await rm(dir, { recursive: true, force: true }); }
});

test('does not roll back cross-region backend when its route test fails', async () => {
  const dir = await mkdtemp(join(tmpdir(), 'smg-rollback-cross-fail-'));
  const registryPath = join(dir, 'regions.json');
  const backupPath = join(dir, 'regions.backup.json');
  const oldCross = { ...previous, id: 'global-cross', baseUrl: 'https://old-cross.example.net' };
  const currentCross = { ...oldCross, baseUrl: 'https://new-cross.example.net' };
  try {
    const initial = { regions: [current], crossRegion: currentCross };
    await writeFile(registryPath, JSON.stringify(initial));
    await writeFile(backupPath, JSON.stringify({ regions: [previous], crossRegion: oldCross }));
    await assert.rejects(rollbackRegion({
      registryPath, backupPath, regionId: 'global-cross', routeCoordinates: '13,43;13.5,43.5', target: 'crossRegion',
      fetchImpl: async url => new URL(url).pathname.startsWith('/nearest/')
        ? new Response(JSON.stringify({ code: 'Ok', waypoints: [{}] }))
        : new Response(JSON.stringify({ code: 'NoRoute', routes: [] }))
    }), /valid driving route/);
    assert.deepEqual(JSON.parse(await readFile(registryPath, 'utf8')), initial);
  } finally { await rm(dir, { recursive: true, force: true }); }
});
