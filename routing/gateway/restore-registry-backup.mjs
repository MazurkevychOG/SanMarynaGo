#!/usr/bin/env node
import { open, readFile, rename, unlink, stat, lstat } from 'node:fs/promises';
import { dirname, basename, join } from 'node:path';
import { pathToFileURL } from 'node:url';
import { validateRegistry } from './validate-registry.mjs';
import { probeRoutingBackend } from './server.mjs';

function inBounds(bounds, point) {
  const [west, south, east, north] = bounds;
  const [lon, lat] = point;
  const longitude = west <= east ? lon >= west && lon <= east : lon >= west || lon <= east;
  return longitude && lat >= south && lat <= north;
}

function parseRouteTests(value, enabledRegions) {
  if (!value || typeof value !== 'object' || Array.isArray(value)) throw new Error('Route test file must be a JSON object keyed by region ID.');
  const tests = new Map();
  for (const region of enabledRegions) {
    const pair = value[region.id];
    if (!Array.isArray(pair) || pair.length !== 2 || pair.some(point =>
      !Array.isArray(point) || point.length !== 2 || !point.every(Number.isFinite) ||
      point[0] < -180 || point[0] > 180 || point[1] < -90 || point[1] > 90
    )) throw new Error('Missing valid two-point route test coordinates for region: ' + region.id);
    if (!pair.every(point => inBounds(region.bounds, point))) throw new Error('Route test coordinates must both be inside bounds for region: ' + region.id);
    tests.set(region.id, pair);
  }
  return tests;
}

async function verifyRoute(region, points, fetchImpl) {
  const url = new URL('route/v1/driving/' + points.map(point => point.join(',')).join(';') + '?overview=false&steps=true',
    region.baseUrl.endsWith('/') ? region.baseUrl : region.baseUrl + '/');
  const controller = new AbortController();
  const timer = setTimeout(() => controller.abort(), 15000);
  try {
    const response = await fetchImpl(url, { headers: { Accept: 'application/json' }, signal: controller.signal });
    if (!response.ok) throw new Error('HTTP ' + response.status);
    const payload = await response.json();
    const route = payload.routes?.[0];
    const steps = route?.legs?.flatMap(leg => leg.steps || []) || [];
    if (payload.code !== 'Ok' || !route || !(route.distance > 0) || !(route.duration > 0) || !steps.length) {
      throw new Error('OSRM did not return a valid route with turn-by-turn steps.');
    }
    return { status: 'passed', distance: route.distance, duration: route.duration };
  } finally { clearTimeout(timer); }
}

export async function restoreRegistryBackup({ registryPath, backupPath, routeTests, apply = false, fetchImpl = fetch }) {
  const directory = dirname(registryPath);
  const expectedPrefix = basename(registryPath) + '.backup-';
  if (dirname(backupPath) !== directory || !basename(backupPath).startsWith(expectedPrefix)) {
    throw new Error('Backup must be a timestamped backup file beside the active registry.');
  }
  const backupStat = await lstat(backupPath);
  if (!backupStat.isFile() || backupStat.isSymbolicLink()) throw new Error('Selected backup must be a regular file, not a symbolic link.');
  const backup = JSON.parse(await readFile(backupPath, 'utf8'));
  const validation = validateRegistry(backup, { strict: true });
  if (validation.errors.length) throw new Error('Backup failed strict validation: ' + validation.errors.join(' '));
  const enabled = [
    ...backup.regions.filter(region => region.enabled !== false),
    ...(backup.crossRegion && backup.crossRegion.enabled !== false ? [backup.crossRegion] : [])
  ];
  if (!enabled.length) throw new Error('Backup contains no enabled regional routing backend.');
  const tests = parseRouteTests(routeTests, enabled);
  const checks = [];
  for (const region of enabled) {
    const health = await probeRoutingBackend(region, fetchImpl, 5000);
    if (health.status !== 'passed') throw new Error('Health check failed for ' + region.id + ': ' + health.reason);
    const route = await verifyRoute(region, tests.get(region.id), fetchImpl);
    checks.push({ id: region.id, health: 'passed', route });
  }
  const report = { backup: basename(backupPath), regionsVerified: checks, mode: apply ? 'apply' : 'dry-run' };
  if (!apply) return { ...report, action: 'Dry-run complete. No files changed. Re-run with --apply only after reviewing this report.' };

  const recoveryLockPath = registryPath + '.recovery.lock';
  const promotionLockPath = registryPath + '.lock';
  let lock;
  try {
    lock = await open(recoveryLockPath, 'wx', 0o600);
    await lock.writeFile(JSON.stringify({ pid: process.pid, startedAt: new Date().toISOString(), operation: 'restore' }) + '\n');
  } catch (error) {
    if (lock) { await lock.close().catch(() => {}); await unlink(recoveryLockPath).catch(() => {}); }
    if (error.code === 'EEXIST') throw new Error('Registry recovery/restore lock exists; inspect it before retrying.');
    throw error;
  }
  let tempPath;
  try {
    try { await stat(promotionLockPath); throw new Error('A promotion lock exists. Run registry recovery and retry after manual inspection.'); }
    catch (error) { if (error.code !== 'ENOENT') throw error; }
    const activeStat = await lstat(registryPath);
    if (!activeStat.isFile() || activeStat.isSymbolicLink()) throw new Error('Active registry must be a regular file, not a symbolic link.');
    const currentBytes = await readFile(registryPath);
    const stamp = new Date().toISOString().replace(/[:.]/g, '-');
    const corruptPath = join(directory, basename(registryPath) + '.pre-restore-' + stamp + '-' + process.pid);
    const corruptHandle = await open(corruptPath, 'wx', 0o600);
    try { await corruptHandle.writeFile(currentBytes); }
    catch (error) { await corruptHandle.close().catch(() => {}); await unlink(corruptPath).catch(() => {}); throw error; }
    await corruptHandle.close();
    tempPath = join(directory, basename(registryPath) + '.restore-' + process.pid);
    const tempHandle = await open(tempPath, 'wx', 0o600);
    try { await tempHandle.writeFile(JSON.stringify(backup, null, 2) + '\n'); }
    catch (error) { await tempHandle.close().catch(() => {}); await unlink(tempPath).catch(() => {}); throw error; }
    await tempHandle.close();
    await rename(tempPath, registryPath);
    tempPath = null;
    return { ...report, restored: true, preservedCurrentFile: basename(corruptPath) };
  } finally {
    if (tempPath) await unlink(tempPath).catch(() => {});
    await lock.close().catch(() => {});
    await unlink(recoveryLockPath).catch(() => {});
  }
}

async function main() {
  const args = process.argv.slice(2);
  const apply = args.includes('--apply');
  const positional = args.filter(arg => arg !== '--apply');
  if (positional.length !== 3) throw new Error('Usage: node restore-registry-backup.mjs ACTIVE_REGISTRY BACKUP_FILE ROUTE_TESTS.json [--apply]');
  const [registryPath, backupPath, routeTestsPath] = positional;
  const routeTests = JSON.parse(await readFile(routeTestsPath, 'utf8'));
  const result = await restoreRegistryBackup({ registryPath, backupPath, routeTests, apply });
  process.stdout.write(JSON.stringify(result, null, 2) + '\n');
}

if (process.argv[1] && import.meta.url === pathToFileURL(process.argv[1]).href) {
  main().catch(error => { process.stderr.write(error.message + '\n'); process.exitCode = 1; });
}
