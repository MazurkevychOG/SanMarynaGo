import test from 'node:test';
import assert from 'node:assert/strict';
import { mkdtemp, writeFile, readFile, readdir, rm, symlink, lstat } from 'node:fs/promises';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import { restoreRegistryBackup } from './restore-registry-backup.mjs';

const registry = {
  regions: [{
    id: 'test-region',
    baseUrl: 'https://router.example.net',
    bounds: [-10, -10, 10, 10],
    enabled: true,
    dataSource: 'test',
    dataRegionPath: 'test/test-latest.osm.pbf',
    osmDataTimestamp: '2026-01-01T00:00:00.000Z',
    graphVersion: 'test-v1',
    graphBuiltAt: '2026-01-02T00:00:00.000Z',
    coverageStatus: 'validated',
    smokeTest: { status: 'passed', checkedAt: '2026-01-02T00:00:00.000Z', coordinate: [0, 0] },
    healthCheckCoordinate: [0, 0]
  }]
};
const routeTests = { 'test-region': [[0, 0], [1, 1]] };
function goodFetch(url) {
  const text = String(url);
  if (text.includes('/nearest/')) return Promise.resolve(new Response(JSON.stringify({ code: 'Ok', waypoints: [{}] }), { status: 200 }));
  return Promise.resolve(new Response(JSON.stringify({
    code: 'Ok',
    routes: [{ distance: 1000, duration: 120, legs: [{ steps: [{ name: 'Test Road' }] }] }]
  }), { status: 200 }));
}

async function fixture() {
  const dir = await mkdtemp(join(tmpdir(), 'smg-restore-'));
  const active = join(dir, 'regions.json');
  const backup = active + '.backup-2026-01-02';
  await writeFile(active, '{broken active registry');
  await writeFile(backup, JSON.stringify(registry));
  return { dir, active, backup };
}

test('dry-run verifies every backend and leaves active registry and backup untouched', async () => {
  const f = await fixture();
  try {
    const before = await readdir(f.dir);
    const result = await restoreRegistryBackup({ registryPath: f.active, backupPath: f.backup, routeTests, fetchImpl: goodFetch });
    assert.equal(result.mode, 'dry-run');
    assert.equal(result.regionsVerified.length, 1);
    assert.equal(result.action.includes('No files changed'), true);
    assert.deepEqual(await readdir(f.dir), before);
    assert.equal(await readFile(f.active, 'utf8'), '{broken active registry');
  } finally { await rm(f.dir, { recursive: true, force: true }); }
});

test('apply restores only after live health and route tests and preserves corrupt active bytes', async () => {
  const f = await fixture();
  try {
    const result = await restoreRegistryBackup({ registryPath: f.active, backupPath: f.backup, routeTests, apply: true, fetchImpl: goodFetch });
    assert.equal(result.restored, true);
    assert.equal(JSON.parse(await readFile(f.active, 'utf8')).regions[0].id, 'test-region');
    assert.equal(await readFile(join(f.dir, result.preservedCurrentFile), 'utf8'), '{broken active registry');
    assert.ok((await readdir(f.dir)).includes('regions.json.backup-2026-01-02'));
  } finally { await rm(f.dir, { recursive: true, force: true }); }
});

test('refuses restore if route smoke test fails and leaves all files unchanged', async () => {
  const f = await fixture();
  try {
    const before = await readdir(f.dir);
    const badFetch = async url => {
      if (String(url).includes('/nearest/')) return new Response(JSON.stringify({ code: 'Ok', waypoints: [{}] }), { status: 200 });
      return new Response(JSON.stringify({ code: 'NoRoute', routes: [] }), { status: 200 });
    };
    await assert.rejects(restoreRegistryBackup({ registryPath: f.active, backupPath: f.backup, routeTests, apply: true, fetchImpl: badFetch }), /valid route/);
    assert.deepEqual(await readdir(f.dir), before);
    assert.equal(await readFile(f.active, 'utf8'), '{broken active registry');
  } finally { await rm(f.dir, { recursive: true, force: true }); }
});

test('refuses restore while a promotion lock exists', async () => {
  const f = await fixture();
  try {
    await writeFile(f.active + '.lock', JSON.stringify({ pid: process.pid }));
    await assert.rejects(restoreRegistryBackup({ registryPath: f.active, backupPath: f.backup, routeTests, apply: true, fetchImpl: goodFetch }), /promotion lock exists/);
    assert.equal(await readFile(f.active, 'utf8'), '{broken active registry');
  } finally { await rm(f.dir, { recursive: true, force: true }); }
});

test('requires explicit coordinates for every enabled backend', async () => {
  const f = await fixture();
  try {
    await assert.rejects(restoreRegistryBackup({ registryPath: f.active, backupPath: f.backup, routeTests: {}, fetchImpl: goodFetch }), /Missing valid two-point route test/);
    assert.equal(await readFile(f.active, 'utf8'), '{broken active registry');
  } finally { await rm(f.dir, { recursive: true, force: true }); }
});

test('rejects a backup symbolic link even when its target is a valid registry', async () => {
  const f = await fixture();
  try {
    const external = join(f.dir, 'outside.json');
    await writeFile(external, JSON.stringify(registry));
    await rm(f.backup);
    await symlink(external, f.backup);
    await assert.rejects(restoreRegistryBackup({ registryPath: f.active, backupPath: f.backup, routeTests, fetchImpl: goodFetch }), /not a symbolic link/);
    assert.equal(await readFile(f.active, 'utf8'), '{broken active registry');
  } finally { await rm(f.dir, { recursive: true, force: true }); }
});

test('refuses to replace an active registry symbolic link', async () => {
  const f = await fixture();
  try {
    const target = join(f.dir, 'active-target.json');
    await writeFile(target, '{external active file');
    await rm(f.active);
    await symlink(target, f.active);
    await assert.rejects(restoreRegistryBackup({ registryPath: f.active, backupPath: f.backup, routeTests, apply: true, fetchImpl: goodFetch }), /not a symbolic link/);
    assert.equal(await readFile(target, 'utf8'), '{external active file');
    assert.equal((await lstat(f.active)).isSymbolicLink(), true);
  } finally { await rm(f.dir, { recursive: true, force: true }); }
});

test('verifies the cross-region backend before allowing a restore dry-run', async () => {
  const f = await fixture();
  try {
    const crossRegion = { ...registry.regions[0], id: 'cross-region' };
    const crossRegistry = { regions: [], crossRegion };
    await writeFile(f.backup, JSON.stringify(crossRegistry));
    const result = await restoreRegistryBackup({
      registryPath: f.active,
      backupPath: f.backup,
      routeTests: { 'cross-region': [[0, 0], [1, 1]] },
      fetchImpl: goodFetch
    });
    assert.equal(result.regionsVerified.length, 1);
    assert.equal(result.regionsVerified[0].id, 'cross-region');
    assert.equal(await readFile(f.active, 'utf8'), '{broken active registry');
  } finally { await rm(f.dir, { recursive: true, force: true }); }
});
