#!/usr/bin/env node
import { readFile, writeFile, copyFile, rename } from 'node:fs/promises';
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

export async function promoteRegion({ registryPath, candidate, routeCoordinates, fetchImpl = fetch }) {
  const coordinates = Array.isArray(routeCoordinates) ? routeCoordinates : parseCoordinates(routeCoordinates);
  const current = JSON.parse(await readFile(registryPath, 'utf8'));
  if (!candidate || typeof candidate.id !== 'string') throw new Error('Candidate backend must include an existing region id.');
  const index = current.regions.findIndex(region => region.id === candidate.id);
  if (index < 0) throw new Error('Candidate id does not match an existing regional backend; this tool only replaces an existing region.');
  const next = { ...current, regions: [...current.regions] };
  const replacement = { ...candidate, enabled: true };
  const validation = validateRegistry({ ...next, regions: next.regions.map((region, i) => i === index ? replacement : region) }, { strict: true });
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
  next.regions[index] = replacement;
  const finalValidation = validateRegistry(next, { strict: true });
  if (finalValidation.errors.length) throw new Error('Final registry validation failed: ' + finalValidation.errors.join(' '));

  const directory = dirname(registryPath);
  const fileName = basename(registryPath);
  const stamp = new Date().toISOString().replace(/[:.]/g, '-');
  const backupPath = join(directory, fileName + '.backup-' + stamp);
  const tempPath = join(directory, fileName + '.next-' + process.pid);
  await copyFile(registryPath, backupPath);
  try {
    await writeFile(tempPath, JSON.stringify(next, null, 2) + '\n', { flag: 'wx', mode: 0o600 });
    await rename(tempPath, registryPath);
  } catch (error) {
    await import('node:fs/promises').then(fs => fs.rm(tempPath, { force: true }));
    throw error;
  }
  return { id: replacement.id, backupPath, switchedAt: new Date().toISOString() };
}

async function main() {
  const [registryPath, candidatePath, routeCoordinates] = process.argv.slice(2);
  if (!registryPath || !candidatePath || !routeCoordinates) {
    throw new Error('Usage: node promote-region.mjs config/regions.json candidate-region.json "originLon,originLat;destinationLon,destinationLat"');
  }
  const candidate = JSON.parse(await readFile(candidatePath, 'utf8'));
  const result = await promoteRegion({ registryPath, candidate, routeCoordinates });
  process.stdout.write('Region ' + result.id + ' switched after live health and route tests. Previous registry backup: ' + result.backupPath + '\n');
}

if (process.argv[1] && import.meta.url === pathToFileURL(process.argv[1]).href) {
  main().catch(error => { process.stderr.write(error.message + '\n'); process.exitCode = 1; });
}
