#!/usr/bin/env node
import { readFile, lstat } from 'node:fs/promises';
import { pathToFileURL } from 'node:url';
import { promoteRegion } from './promote-region.mjs';
import { validateRegistry } from './validate-registry.mjs';

/**
 * Restore one region from a previous registry snapshot.
 * The normal promotion health and route checks run before the active registry changes.
 */
export async function rollbackRegion({ registryPath, backupPath, regionId, routeCoordinates, fetchImpl = fetch }) {
  if (!regionId || typeof regionId !== 'string') throw new Error('A region id is required.');
  const backupStat = await lstat(backupPath);
  if (!backupStat.isFile() || backupStat.isSymbolicLink()) throw new Error('Rollback backup must be a regular file, not a symbolic link.');
  const backup = JSON.parse(await readFile(backupPath, 'utf8'));
  const validation = validateRegistry(backup, { strict: true });
  if (validation.errors.length) throw new Error('Rollback backup failed strict registry validation: ' + validation.errors.join(' '));
  const candidate = backup.regions.find(region => region.id === regionId);
  if (!candidate) throw new Error('Rollback backup does not contain region: ' + regionId);
  return promoteRegion({ registryPath, candidate, routeCoordinates, mode: 'replace', fetchImpl });
}

async function main() {
  const [registryPath, backupPath, regionId, routeCoordinates] = process.argv.slice(2);
  if (!registryPath || !backupPath || !regionId || !routeCoordinates || process.argv.length !== 6) {
    throw new Error('Usage: node rollback-region.mjs config/regions.json regions.json.backup-TIMESTAMP REGION_ID "originLon,originLat;destinationLon,destinationLat"');
  }
  const result = await rollbackRegion({ registryPath, backupPath, regionId, routeCoordinates });
  process.stdout.write('Region ' + result.id + ' rolled back after live health and route tests. Previous registry backup: ' + result.backupPath + '\n');
}

if (process.argv[1] && import.meta.url === pathToFileURL(process.argv[1]).href) {
  main().catch(error => { process.stderr.write(error.message + '\\n'); process.exitCode = 1; });
}
