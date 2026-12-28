import test from 'node:test';
import assert from 'node:assert/strict';
import { mkdtemp, writeFile, readdir, rm } from 'node:fs/promises';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import { inspectRegistryBackups } from './inspect-registry-backups.mjs';

const validRegistry = {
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

test('finds a strictly valid backup when the active registry is corrupt without changing files', async () => {
  const dir = await mkdtemp(join(tmpdir(), 'smg-backup-inspect-'));
  const registryPath = join(dir, 'regions.json');
  try {
    await writeFile(registryPath, '{"regions":');
    await writeFile(registryPath + '.backup-2026-01-02', JSON.stringify(validRegistry));
    await writeFile(registryPath + '.backup-2026-01-01', '{"regions":[]}');
    const before = await readdir(dir);
    const result = await inspectRegistryBackups({ registryPath });
    assert.equal(result.activeValid, false);
    assert.equal(result.backups.length, 2);
    assert.equal(result.backups[0].eligibleForManualReview, true);
    assert.equal(result.backups[0].requiresLiveRouteVerification, true);
    assert.equal(result.backups[1].eligibleForManualReview, false);
    assert.match(result.recommendedAction, /live health and route smoke tests/);
    assert.deepEqual(await readdir(dir), before);
    assert.equal(await (await import('node:fs/promises')).readFile(registryPath, 'utf8'), '{"regions":');
  } finally { await rm(dir, { recursive: true, force: true }); }
});

test('does not treat an empty or disabled backup as a usable routing fallback', async () => {
  const dir = await mkdtemp(join(tmpdir(), 'smg-backup-empty-'));
  const registryPath = join(dir, 'regions.json');
  try {
    await writeFile(registryPath, JSON.stringify(validRegistry));
    await writeFile(registryPath + '.backup-empty', JSON.stringify({ regions: [] }));
    const result = await inspectRegistryBackups({ registryPath });
    assert.equal(result.activeValid, true);
    assert.equal(result.backups[0].valid, true);
    assert.equal(result.backups[0].enabledRegions, 0);
    assert.equal(result.backups[0].eligibleForManualReview, false);
  } finally { await rm(dir, { recursive: true, force: true }); }
});

test('ignores directories and unrelated files when enumerating backups', async () => {
  const dir = await mkdtemp(join(tmpdir(), 'smg-backup-files-'));
  const registryPath = join(dir, 'regions.json');
  try {
    await writeFile(registryPath, JSON.stringify(validRegistry));
    await writeFile(registryPath + '.backup-one', JSON.stringify(validRegistry));
    await writeFile(registryPath + '.next-123', JSON.stringify(validRegistry));
    const { mkdir } = await import('node:fs/promises');
    await mkdir(registryPath + '.backup-directory');
    const result = await inspectRegistryBackups({ registryPath });
    assert.equal(result.backups.length, 1);
    assert.equal(result.backups[0].file, 'regions.json.backup-one');
  } finally { await rm(dir, { recursive: true, force: true }); }
});

test('counts an enabled cross-region backend as a usable backup', async () => {
  const dir = await mkdtemp(join(tmpdir(), 'smg-backup-cross-region-'));
  const registryPath = join(dir, 'regions.json');
  try {
    const crossRegionRegistry = { regions: [], crossRegion: { ...validRegistry.regions[0], id: 'cross-region' } };
    await writeFile(registryPath, '{"regions":');
    await writeFile(registryPath + '.backup-cross', JSON.stringify(crossRegionRegistry));
    const result = await inspectRegistryBackups({ registryPath });
    assert.equal(result.backups[0].valid, true);
    assert.equal(result.backups[0].enabledRegions, 1);
    assert.equal(result.backups[0].eligibleForManualReview, true);
  } finally { await rm(dir, { recursive: true, force: true }); }
});
