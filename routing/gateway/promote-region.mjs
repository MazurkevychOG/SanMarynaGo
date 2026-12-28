#!/usr/bin/env node
import { readFile, writeFile, rename, open, unlink } from 'node:fs/promises';
import { dirname, basename, join } from 'node:path';
import { pathToFileURL } from 'node:url';
import { validateRegistry } from './validate-registry.mjs';
import { probeRoutingBackend } from './server.mjs';

function parseCoordinates(value) {
  const points = String(value || '').split(';').map(pair => pair.split(',').map(Number));
  if (points.length !== 2 || points.some(point => point.length !== 2 ||
      !Number.isFinite(point[0]) || !Number.isFinite(point[1]) ||
      point[0] < -180 || point[0] > 180 || point[1] < -90 || point[1] > 90)) {
    throw new Error('Route test coordinates must be lon,lat;lon,lat with valid global coordinates.');
  }
  return points;
}

export async function promoteRegion({ registryPath, candidate, routeCoordinates, mode = 'replace', target = 'region', fetchImpl = fetch, renameImpl = rename }) {
  // Serialize promotions and rollbacks per registry. A stale lock fails closed for manual recovery.
  const lockPath = registryPath + '.lock';
  let lockHandle;
  try {
    lockHandle = await open(lockPath, 'wx', 0o600);
    await lockHandle.writeFile(JSON.stringify({ pid: process.pid, bootId: await readFile('/proc/sys/kernel/random/boot_id', 'utf8').catch(() => null), startedAt: new Date().toISOString() }) + '\n');
    const recoveryLockExists = await readFile(registryPath + '.recovery.lock').then(() => true).catch(error => { if (error.code === 'ENOENT') return false; throw error; });
    if (recoveryLockExists) throw new Error('Registry recovery is active; retry promotion after recovery completes.');
  } catch (error) {
    // If this process created the lock but could not finish writing its metadata,
    // remove only that newly-created lock. Never remove somebody else's lock.
    if (lockHandle) {
      await lockHandle.close().catch(() => {});
      await unlink(lockPath).catch(() => {});
    }
    if (error.code === 'EEXIST') throw new Error('Another registry promotion/rollback is active, or a stale lock needs manual review: ' + lockPath);
    throw error;
  }
  try {
    const coordinates = Array.isArray(routeCoordinates) ? routeCoordinates : parseCoordinates(routeCoordinates);
    const current = JSON.parse(await readFile(registryPath, 'utf8'));
    if (!candidate || typeof candidate.id !== 'string') throw new Error('Candidate backend must include a backend id.');
    if (!['add', 'replace'].includes(mode)) throw new Error('Mode must be add or replace.');
    if (!['region', 'crossRegion'].includes(target)) throw new Error('Target must be region or crossRegion.');
    const index = target === 'region' ? current.regions.findIndex(region => region.id === candidate.id) : (current.crossRegion?.id === candidate.id ? 0 : -1);
    if (target === 'region' && mode === 'add' && index >= 0) throw new Error('Region id already exists; use replace mode to update it.');
    if (target === 'region' && mode === 'replace' && index < 0) throw new Error('Region id does not exist; use add mode to register a new region.');
    if (target === 'crossRegion' && mode === 'add' && current.crossRegion) throw new Error('A cross-region backend already exists; use replace mode to update it.');
    if (target === 'crossRegion' && mode === 'replace' && !current.crossRegion) throw new Error('No cross-region backend exists; use add mode to register one.');
    const next = { ...current, regions: [...current.regions] };
    const replacement = { ...candidate, enabled: true };
    const proposed = target === 'region'
      ? { ...next, regions: mode === 'add' ? [...next.regions, replacement] : next.regions.map((region, i) => i === index ? replacement : region) }
      : { ...next, crossRegion: replacement };
    const validation = validateRegistry(proposed, { strict: true });
    if (validation.errors.length) throw new Error('Candidate registry validation failed: ' + validation.errors.join(' '));
  
    const nearest = await probeRoutingBackend(replacement, fetchImpl, 5000);
    if (nearest.status !== 'passed') throw new Error('Candidate backend health check failed: ' + nearest.reason);
  
    const [west, south, east, north] = replacement.bounds;
    for (const [lon, lat] of coordinates) {
      const inLongitude = west <= east ? lon >= west && lon <= east : lon >= west || lon <= east;
      if (!inLongitude || lat < south || lat > north) {
        throw new Error('Both route smoke-test coordinates must be inside the candidate backend bounds.');
      }
    }
    const [origin, destination] = coordinates;
    const routeUrl = new URL('/route/v1/driving/' + origin.join(',') + ';' + destination.join(',') + '?overview=false&steps=true', replacement.baseUrl);
    const controller = new AbortController();
    const timeout = setTimeout(() => controller.abort(), 15000);
    try {
      const response = await fetchImpl(routeUrl, { headers: { Accept: 'application/json' }, signal: controller.signal });
      if (!response.ok) throw new Error('Candidate route smoke test returned HTTP ' + response.status);
      const payload = await response.json();
      const route = payload.routes?.[0];
      const steps = route?.legs?.flatMap(leg => leg.steps || []) || [];
      if (payload.code !== 'Ok' || !route || !(route.distance > 0) || !(route.duration > 0) || steps.length === 0) {
        throw new Error('Candidate did not return a valid driving route with turn-by-turn steps.');
      }
    } finally {
      clearTimeout(timeout);
    }
  
    replacement.smokeTest = {
      status: 'passed',
      checkedAt: new Date().toISOString(),
      coordinate: coordinates[0]
    };
    if (target === 'region') {
      if (mode === 'add') next.regions.push(replacement);
      else next.regions[index] = replacement;
    } else next.crossRegion = replacement;
    const finalValidation = validateRegistry(next, { strict: true });
    if (finalValidation.errors.length) throw new Error('Final registry validation failed: ' + finalValidation.errors.join(' '));
  
    const directory = dirname(registryPath);
    const fileName = basename(registryPath);
    const stamp = new Date().toISOString().replace(/[:.]/g, '-');
    const tempPath = join(directory, fileName + '.next-' + process.pid);
    const currentBytes = await readFile(registryPath);
    let backupPath;
    let backupHandle;
    for (let suffix = 0; suffix < 100; suffix += 1) {
      const candidatePath = join(directory, fileName + '.backup-' + stamp + '-' + process.pid + (suffix ? '-' + suffix : ''));
      try {
        backupHandle = await open(candidatePath, 'wx', 0o600);
        backupPath = candidatePath;
        break;
      } catch (error) {
        if (error.code !== 'EEXIST') throw error;
      }
    }
    if (!backupHandle) throw new Error('Could not allocate a unique registry backup path.');
    try {
      await backupHandle.writeFile(currentBytes);
    } catch (error) {
      await backupHandle.close().catch(() => {});
      await unlink(backupPath).catch(() => {});
      throw error;
    }
    await backupHandle.close();
    try {
      await writeFile(tempPath, JSON.stringify(next, null, 2) + '\n', { flag: 'wx', mode: 0o600 });
      await renameImpl(tempPath, registryPath);
    } catch (error) {
      await import('node:fs/promises').then(fs => fs.rm(tempPath, { force: true }));
      throw error;
    }
    return { id: replacement.id, target, backupPath, switchedAt: new Date().toISOString() };
  } finally {
    await lockHandle.close().catch(() => {});
    await unlink(lockPath).catch(() => {});
  }
}

export async function promoteCrossRegion(options) {
  return promoteRegion({ ...options, target: 'crossRegion' });
}

async function main() {
  const args = process.argv.slice(2);
  const mode = args.includes('--add') ? 'add' : 'replace';
  const positional = args.filter(arg => arg !== '--add');
  const [registryPath, candidatePath, routeCoordinates] = positional;
  if (!registryPath || !candidatePath || !routeCoordinates || positional.length !== 3) {
    throw new Error('Usage: node promote-region.mjs config/regions.json candidate-region.json "originLon,originLat;destinationLon,destinationLat" [--add]');
  }
  const candidate = JSON.parse(await readFile(candidatePath, 'utf8'));
  const result = await promoteRegion({ registryPath, candidate, routeCoordinates, mode });
  process.stdout.write('Region ' + result.id + ' ' + (mode === 'add' ? 'registered' : 'replaced') + ' after live health and route tests. Previous registry backup: ' + result.backupPath + '\n');
}

if (process.argv[1] && import.meta.url === pathToFileURL(process.argv[1]).href) {
  main().catch(error => { process.stderr.write(error.message + '\n'); process.exitCode = 1; });
}
