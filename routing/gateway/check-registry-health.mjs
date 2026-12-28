#!/usr/bin/env node
import { readFile } from 'node:fs/promises';
import { pathToFileURL } from 'node:url';

async function probe(region, timeoutMs) {
  if (!Array.isArray(region.healthCheckCoordinate) || region.healthCheckCoordinate.length !== 2) {
    return { id: region.id, status: 'skipped', reason: 'healthCheckCoordinate is not configured' };
  }
  const [lon, lat] = region.healthCheckCoordinate;
  const url = new URL(`/nearest/v1/driving/${lon},${lat}?number=1`, region.baseUrl);
  const controller = new AbortController();
  const timer = setTimeout(() => controller.abort(), timeoutMs);
  try {
    const response = await fetch(url, { signal: controller.signal, headers: { accept: 'application/json' } });
    if (!response.ok) return { id: region.id, status: 'failed', reason: `HTTP ${response.status}` };
    const body = await response.json();
    if (body.code !== 'Ok' || !Array.isArray(body.waypoints) || body.waypoints.length < 1) {
      return { id: region.id, status: 'failed', reason: 'OSRM nearest response was invalid' };
    }
    return { id: region.id, status: 'passed', checkedAt: new Date().toISOString() };
  } catch (error) {
    return { id: region.id, status: 'failed', reason: controller.signal.aborted ? 'timeout' : 'connection or response error' };
  } finally {
    clearTimeout(timer);
  }
}

export async function checkRegistryHealth(registry, { timeoutMs = 5000 } = {}) {
  const backends = [
    ...(registry.regions || []).filter(item => item.enabled !== false),
    ...(registry.crossRegion && registry.crossRegion.enabled !== false ? [registry.crossRegion] : [])
  ];
  const results = await Promise.all(backends.map(item => probe(item, timeoutMs)));
  const ready = results.length > 0 && results.every(item => item.status === 'passed');
  return { status: ready ? 'ready' : 'not_ready', checkedAt: new Date().toISOString(), backends: results };
}

async function main() {
  const args = process.argv.slice(2);
  const strict = args.includes('--strict');
  const path = args.find(value => value !== '--strict') || new URL('./regions.json', import.meta.url);
  const registry = JSON.parse(await readFile(path, 'utf8'));
  const result = await checkRegistryHealth(registry);
  process.stdout.write(JSON.stringify(result, null, 2) + '\n');
  if (strict && result.status !== 'ready') process.exitCode = 1;
}

if (process.argv[1] && import.meta.url === pathToFileURL(process.argv[1]).href) {
  main().catch(error => { process.stderr.write(error.message + '\n'); process.exitCode = 1; });
}
