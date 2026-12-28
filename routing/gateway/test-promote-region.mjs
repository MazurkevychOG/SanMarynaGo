import test from 'node:test';
import assert from 'node:assert/strict';
import { mkdtemp, readFile, writeFile, readdir, rm } from 'node:fs/promises';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import { promoteRegion } from './promote-region.mjs';

const oldRegion = {
  id: 'region-a', baseUrl: 'https://old-router.example.net', bounds: [10, 40, 20, 50], enabled: true,
  dataSource: 'geofabrik', dataRegionPath: 'europe/region-a',
  osmDataTimestamp: '2026-12-01T00:00:00Z', graphVersion: 'old-graph', graphBuiltAt: '2026-12-02T00:00:00Z',
  coverageStatus: 'validated', healthCheckCoordinate: [13, 43],
  smokeTest: { status: 'passed', checkedAt: '2026-12-02T00:00:00Z', coordinate: [13, 43] }
};
const candidate = { ...oldRegion, baseUrl: 'https://new-router.example.net', graphVersion: 'new-graph' };
const fakeFetch = async url => {
  const path = new URL(url).pathname;
  if (path.startsWith('/nearest/')) return new Response(JSON.stringify({ code: 'Ok', waypoints: [{ location: [13, 43] }] }));
  if (path.startsWith('/route/')) return new Response(JSON.stringify({
    code: 'Ok', routes: [{ distance: 1000, duration: 100, legs: [{ steps: [{ name: 'Test road' }] }] }]
  }));
  return new Response('{}', { status: 404 });
};

test('promotes a candidate only after health and route tests, preserving a rollback copy', async () => {
  const dir = await mkdtemp(join(tmpdir(), 'smg-promote-'));
  const registryPath = join(dir, 'regions.json');
  try {
    await writeFile(registryPath, JSON.stringify({ regions: [oldRegion], crossRegion: null }));
    const result = await promoteRegion({ registryPath, candidate, routeCoordinates: '13,43;13.5,43.5', fetchImpl: fakeFetch });
    const saved = JSON.parse(await readFile(registryPath, 'utf8'));
    assert.equal(saved.regions[0].baseUrl, candidate.baseUrl);
    assert.equal(saved.regions[0].graphVersion, 'new-graph');
    assert.equal(saved.regions[0].smokeTest.status, 'passed');
    const backup = JSON.parse(await readFile(result.backupPath, 'utf8'));
    assert.equal(backup.regions[0].baseUrl, oldRegion.baseUrl);
  } finally { await rm(dir, { recursive: true, force: true }); }
});

test('does not change registry when candidate route test fails', async () => {
  const dir = await mkdtemp(join(tmpdir(), 'smg-promote-fail-'));
  const registryPath = join(dir, 'regions.json');
  try {
    const initial = { regions: [oldRegion], crossRegion: null };
    await writeFile(registryPath, JSON.stringify(initial));
    await assert.rejects(promoteRegion({
      registryPath, candidate, routeCoordinates: '13,43;13.5,43.5',
      fetchImpl: async url => new URL(url).pathname.startsWith('/nearest/')
        ? new Response(JSON.stringify({ code: 'Ok', waypoints: [{}] }))
        : new Response(JSON.stringify({ code: 'NoRoute', routes: [] }))
    }), /valid driving route/);
    assert.deepEqual(JSON.parse(await readFile(registryPath, 'utf8')), initial);
  } finally { await rm(dir, { recursive: true, force: true }); }
});

test('registers a first region with --add semantics and preserves existing regions', async () => {
  const dir = await mkdtemp(join(tmpdir(), 'smg-promote-add-'));
  const registryPath = join(dir, 'regions.json');
  const first = { ...oldRegion, id: 'region-existing' };
  const added = { ...candidate, id: 'region-new' };
  try {
    const initial = { regions: [first], crossRegion: null };
    await writeFile(registryPath, JSON.stringify(initial));
    const result = await promoteRegion({
      registryPath, candidate: added, mode: 'add',
      routeCoordinates: '13,43;13.5,43.5', fetchImpl: fakeFetch
    });
    const saved = JSON.parse(await readFile(registryPath, 'utf8'));
    assert.equal(saved.regions.length, 2);
    assert.equal(saved.regions[0].id, 'region-existing');
    assert.equal(saved.regions[1].id, 'region-new');
    assert.equal(result.id, 'region-new');
  } finally { await rm(dir, { recursive: true, force: true }); }
});

test('add mode refuses duplicate IDs without modifying registry', async () => {
  const dir = await mkdtemp(join(tmpdir(), 'smg-promote-add-duplicate-'));
  const registryPath = join(dir, 'regions.json');
  try {
    const initial = { regions: [oldRegion], crossRegion: null };
    await writeFile(registryPath, JSON.stringify(initial));
    await assert.rejects(promoteRegion({
      registryPath, candidate, mode: 'add',
      routeCoordinates: '13,43;13.5,43.5', fetchImpl: fakeFetch
    }), /already exists/);
    assert.deepEqual(JSON.parse(await readFile(registryPath, 'utf8')), initial);
  } finally { await rm(dir, { recursive: true, force: true }); }
});

test('serializes concurrent promotions for the same registry', async () => {
  const dir = await mkdtemp(join(tmpdir(), 'smg-promote-lock-'));
  const registryPath = join(dir, 'regions.json');
  let releaseNearest;
  const nearestGate = new Promise(resolve => { releaseNearest = resolve; });
  let nearestStarted;
  const started = new Promise(resolve => { nearestStarted = resolve; });
  const slowFetch = async url => {
    if (new URL(url).pathname.startsWith('/nearest/')) {
      nearestStarted();
      await nearestGate;
      return new Response(JSON.stringify({ code: 'Ok', waypoints: [{}] }));
    }
    return new Response(JSON.stringify({ code: 'Ok', routes: [{ distance: 100, duration: 10, legs: [{ steps: [{}] }] }] }));
  };
  try {
    await writeFile(registryPath, JSON.stringify({ regions: [oldRegion], crossRegion: null }));
    const first = promoteRegion({ registryPath, candidate, routeCoordinates: '13,43;13.5,43.5', fetchImpl: slowFetch });
    await started;
    await assert.rejects(promoteRegion({
      registryPath, candidate, routeCoordinates: '13,43;13.5,43.5', fetchImpl: fakeFetch
    }), /Another registry promotion\/rollback is active/);
    releaseNearest();
    await first;
    assert.equal(JSON.parse(await readFile(registryPath, 'utf8')).regions[0].baseUrl, candidate.baseUrl);
  } finally {
    releaseNearest?.();
    await rm(dir, { recursive: true, force: true });
  }
});

test('fails closed on a pre-existing lock and preserves it for manual review', async () => {
  const dir = await mkdtemp(join(tmpdir(), 'smg-promote-stale-lock-'));
  const registryPath = join(dir, 'regions.json');
  const lockPath = registryPath + '.lock';
  const initial = { regions: [oldRegion], crossRegion: null };
  try {
    await writeFile(registryPath, JSON.stringify(initial));
    await writeFile(lockPath, JSON.stringify({ pid: 999999, startedAt: '2026-12-01T00:00:00.000Z' }));
    await assert.rejects(promoteRegion({
      registryPath, candidate, routeCoordinates: '13,43;13.5,43.5', fetchImpl: fakeFetch
    }), /stale lock needs manual review/);
    assert.deepEqual(JSON.parse(await readFile(registryPath, 'utf8')), initial);
    assert.match(await readFile(lockPath, 'utf8'), /999999/);
  } finally { await rm(dir, { recursive: true, force: true }); }
});

test('creates distinct exclusive backups across rapid registry promotions', async () => {
  const dir = await mkdtemp(join(tmpdir(), 'smg-promote-backups-'));
  const registryPath = join(dir, 'regions.json');
  const nextCandidate = { ...candidate, baseUrl: 'https://third-router.example.net', graphVersion: 'third-graph' };
  try {
    await writeFile(registryPath, JSON.stringify({ regions: [oldRegion], crossRegion: null }));
    const first = await promoteRegion({ registryPath, candidate, routeCoordinates: '13,43;13.5,43.5', fetchImpl: fakeFetch });
    const second = await promoteRegion({ registryPath, candidate: nextCandidate, routeCoordinates: '13,43;13.5,43.5', fetchImpl: fakeFetch });
    assert.notEqual(first.backupPath, second.backupPath);
    assert.equal(JSON.parse(await readFile(first.backupPath, 'utf8')).regions[0].baseUrl, oldRegion.baseUrl);
    assert.equal(JSON.parse(await readFile(second.backupPath, 'utf8')).regions[0].baseUrl, candidate.baseUrl);
  } finally { await rm(dir, { recursive: true, force: true }); }
});

test('keeps the old registry and a usable backup when atomic switch fails', async () => {
  const dir = await mkdtemp(join(tmpdir(), 'smg-promote-switch-failure-'));
  const registryPath = join(dir, 'regions.json');
  const initial = { regions: [oldRegion], crossRegion: null };
  try {
    await writeFile(registryPath, JSON.stringify(initial));
    await assert.rejects(promoteRegion({
      registryPath, candidate, routeCoordinates: '13,43;13.5,43.5', fetchImpl: fakeFetch,
      renameImpl: async () => { const error = new Error('simulated atomic rename interruption'); error.code = 'EIO'; throw error; }
    }), /simulated atomic rename interruption/);
    assert.deepEqual(JSON.parse(await readFile(registryPath, 'utf8')), initial);
    const files = await readdir(dir);
    const backups = files.filter(name => name.startsWith('regions.json.backup-'));
    assert.equal(backups.length, 1);
    assert.deepEqual(JSON.parse(await readFile(join(dir, backups[0]), 'utf8')), initial);
    assert.equal(files.some(name => name.startsWith('regions.json.next-')), false);
    assert.equal(files.includes('regions.json.lock'), false);
  } finally { await rm(dir, { recursive: true, force: true }); }
});

test('promotion refuses to start while crash recovery owns the registry', async () => {
  const dir = await mkdtemp(join(tmpdir(), 'smg-promote-recovery-lock-'));
  const registryPath = join(dir, 'regions.json');
  try {
    await writeFile(registryPath, JSON.stringify({ regions: [oldRegion], crossRegion: null }));
    await writeFile(registryPath + '.recovery.lock', JSON.stringify({ pid: process.pid }));
    await assert.rejects(promoteRegion({
      registryPath, candidate, routeCoordinates: '13,43;13.5,43.5', fetchImpl: fakeFetch
    }), /Registry recovery is active/);
    assert.deepEqual(JSON.parse(await readFile(registryPath, 'utf8')).regions[0], oldRegion);
    assert.ok((await readdir(dir)).includes('regions.json.recovery.lock'));
    assert.ok(!(await readdir(dir)).includes('regions.json.lock'));
  } finally { await rm(dir, { recursive: true, force: true }); }
});

test('promotes cross-region backend only after health and route tests', async () => {
  const dir = await mkdtemp(join(tmpdir(), 'smg-promote-cross-'));
  const registryPath = join(dir, 'regions.json');
  const oldCross = { ...oldRegion, id: 'global-cross', baseUrl: 'https://old-cross.example.net', graphVersion: 'cross-old' };
  const nextCross = { ...oldCross, baseUrl: 'https://new-cross.example.net', graphVersion: 'cross-new' };
  try {
    await writeFile(registryPath, JSON.stringify({ regions: [oldRegion], crossRegion: oldCross }));
    const { promoteCrossRegion } = await import('./promote-region.mjs');
    const result = await promoteCrossRegion({ registryPath, candidate: nextCross, routeCoordinates: '13,43;13.5,43.5', fetchImpl: fakeFetch });
    const saved = JSON.parse(await readFile(registryPath, 'utf8'));
    assert.equal(saved.crossRegion.baseUrl, nextCross.baseUrl);
    assert.equal(saved.regions[0].baseUrl, oldRegion.baseUrl);
    assert.equal(JSON.parse(await readFile(result.backupPath, 'utf8')).crossRegion.baseUrl, oldCross.baseUrl);
  } finally { await rm(dir, { recursive: true, force: true }); }
});

test('leaves cross-region registry unchanged when candidate route test fails', async () => {
  const dir = await mkdtemp(join(tmpdir(), 'smg-promote-cross-fail-'));
  const registryPath = join(dir, 'regions.json');
  const oldCross = { ...oldRegion, id: 'global-cross', baseUrl: 'https://old-cross.example.net' };
  const nextCross = { ...oldCross, baseUrl: 'https://new-cross.example.net' };
  try {
    const initial = { regions: [oldRegion], crossRegion: oldCross };
    await writeFile(registryPath, JSON.stringify(initial));
    await assert.rejects((await import('./promote-region.mjs')).promoteCrossRegion({
      registryPath, candidate: nextCross, routeCoordinates: '13,43;13.5,43.5',
      fetchImpl: async url => new URL(url).pathname.startsWith('/nearest/')
        ? new Response(JSON.stringify({ code: 'Ok', waypoints: [{}] }))
        : new Response(JSON.stringify({ code: 'NoRoute', routes: [] }))
    }), /valid driving route/);
    assert.deepEqual(JSON.parse(await readFile(registryPath, 'utf8')), initial);
  } finally { await rm(dir, { recursive: true, force: true }); }
});

test('registers the first cross-region backend when explicitly using add mode', async () => {
  const dir = await mkdtemp(join(tmpdir(), 'smg-promote-cross-add-'));
  const registryPath = join(dir, 'regions.json');
  const cross = { ...oldRegion, id: 'global-cross', baseUrl: 'https://first-cross.example.net' };
  try {
    await writeFile(registryPath, JSON.stringify({ regions: [oldRegion], crossRegion: null }));
    const { promoteCrossRegion } = await import('./promote-region.mjs');
    const result = await promoteCrossRegion({ registryPath, candidate: cross, routeCoordinates: '13,43;13.5,43.5', mode: 'add', fetchImpl: fakeFetch });
    const saved = JSON.parse(await readFile(registryPath, 'utf8'));
    assert.equal(saved.crossRegion.id, 'global-cross');
    assert.equal(saved.regions.length, 1);
    assert.equal(result.target, 'crossRegion');
  } finally { await rm(dir, { recursive: true, force: true }); }
});
