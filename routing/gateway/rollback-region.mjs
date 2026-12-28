#!/usr/bin/env node
import { readFile, lstat } from 'node:fs/promises';
import { pathToFileURL } from 'node:url';
import { promoteRegion, promoteCrossRegion } from './promote-region.mjs';
import { validateRegistry } from './validate-registry.mjs';

/**
 * Restore one regional or cross-region backend from a previous registry snapshot.
 * Live health and route checks run before the active registry changes.
 */
export async function rollbackRegion({ registryPath, backupPath, regionId, routeCoordinates, target = 'region', fetchImpl = fetch }) {
  if (!regionId || typeof regionId !== 'string') throw new Error('A backend id is required.');
  if (!['region', 'crossRegion'].includes(target)) throw new Error('Target must be region or crossRegion.');
  const backupStat = await lstat(backupPath);
  if (!backupStat.isFile() || backupStat.isSymbolicLink()) throw new Error('Rollback backup must be a regular file, not a symbolic link.');
  const backup = JSON.parse(await readFile(backupPath, 'utf8'));
  const validation = validateRegistry(backup, { strict: true });
  if (validation.errors.length) throw new Error('Rollback backup failed strict registry validation: ' + validation.errors.join(' '));
  const candidate = target === 'region'
    ? backup.regions.find(region => region.id === regionId)
    : (backup.crossRegion?.id === regionId ? backup.crossRegion : null);
  if (!candidate) throw new Error('Rollback backup does not contain ' + target + ' backend: ' + regionId);
  return target === 'crossRegion'
    ? promoteCrossRegion({ registryPath, candidate, routeCoordinates, mode: 'replace', fetchImpl })
    : promoteRegion({ registryPath, candidate, routeCoordinates, mode: 'replace', fetchImpl });
}

async function main() {
  const args = process.argv.slice(2);
  const target = args.includes('--cross-region') ? 'crossRegion' : 'region';
  const positional = args.filter(arg => arg !== '--cross-region');
  const [registryPath, backupPath, regionId, routeCoordinates] = positional;
  if (!registryPath || !backupPath || !regionId || !routeCoordinates || positional.length !== 4) {
    throw new Error('Usage: node rollback-region.mjs ACTIVE_REGISTRY BACKUP_FILE BACKEND_ID "originLon,originLat;destinationLon,destinationLat" [--cross-region]');
  }
  const result = await rollbackRegion({ registryPath, backupPath, regionId, routeCoordinates, target });
  process.stdout.write((target === 'crossRegion' ? 'Cross-region backend ' : 'Region ') + result.id + ' rolled back after live health and route tests. Previous registry backup: ' + result.backupPath + '\n');
}

if (process.argv[1] && import.meta.url === pathToFileURL(process.argv[1]).href) {
  main().catch(error => { process.stderr.write(error.message + '\n'); process.exitCode = 1; });
}
