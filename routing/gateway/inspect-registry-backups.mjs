#!/usr/bin/env node
import { readFile, readdir } from 'node:fs/promises';
import { dirname, basename, join } from 'node:path';
import { pathToFileURL } from 'node:url';
import { validateRegistry } from './validate-registry.mjs';

async function inspectFile(path) {
  try {
    const registry = JSON.parse(await readFile(path, 'utf8'));
    const validation = validateRegistry(registry, { strict: true });
    const enabledRegions = (Array.isArray(registry?.regions)
      ? registry.regions.filter(region => region?.enabled !== false).length
      : 0) + (registry?.crossRegion && registry.crossRegion.enabled !== false ? 1 : 0);
    return {
      readable: true,
      valid: validation.errors.length === 0,
      enabledRegions,
      errors: validation.errors,
      warnings: validation.warnings
    };
  } catch (error) {
    return { readable: false, valid: false, enabledRegions: 0, errors: [error.message], warnings: [] };
  }
}

export async function inspectRegistryBackups({ registryPath }) {
  const active = await inspectFile(registryPath);
  const directory = dirname(registryPath);
  const prefix = basename(registryPath) + '.backup-';
  const entries = await readdir(directory, { withFileTypes: true });
  const names = entries
    .filter(entry => entry.isFile() && entry.name.startsWith(prefix))
    .map(entry => entry.name)
    .sort((a, b) => b.localeCompare(a));

  const backups = [];
  for (const name of names) {
    const checked = await inspectFile(join(directory, name));
    backups.push({
      file: name,
      ...checked,
      eligibleForManualReview: checked.valid && checked.enabledRegions > 0,
      requiresLiveRouteVerification: true
    });
  }

  return {
    activeFile: basename(registryPath),
    activeValid: active.valid,
    activeEnabledRegions: active.enabledRegions,
    activeErrors: active.errors,
    backups,
    recommendedAction: active.valid
      ? 'Keep the active registry. Review backups only as needed.'
      : backups.some(item => item.eligibleForManualReview)
        ? 'Active registry is invalid. Review a validated backup manually, then run live health and route smoke tests before any explicit restore or promotion.'
        : 'Active registry is invalid and no backup passed strict validation with an enabled backend. Do not switch routing.'
  };
}

async function main() {
  const [registryPath, ...extra] = process.argv.slice(2);
  if (!registryPath || extra.length) {
    throw new Error('Usage: node inspect-registry-backups.mjs PATH/regions.json');
  }
  const result = await inspectRegistryBackups({ registryPath });
  process.stdout.write(JSON.stringify(result, null, 2) + '\n');
  if (!result.activeValid) process.exitCode = 2;
}

if (process.argv[1] && import.meta.url === pathToFileURL(process.argv[1]).href) {
  main().catch(error => { process.stderr.write(error.message + '\n'); process.exitCode = 1; });
}
