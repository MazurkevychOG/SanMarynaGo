#!/usr/bin/env node
import fs from 'node:fs';
import path from 'node:path';

const fail = message => { throw new Error(message); };
const [registryPath,dataDir,backendId,dataset,dataRegionPath] = process.argv.slice(2);
if (!registryPath || !dataDir || !backendId || !dataset || !dataRegionPath || process.argv.length !== 7) {
  console.error('Usage: resolve-baseline-manifest.mjs REGISTRY DATA_DIR BACKEND_ID DATASET DATA_REGION_PATH');
  process.exit(2);
}
try {
  const safe = value => typeof value === 'string' && /^[A-Za-z0-9_-]+$/.test(value);
  if (!/^[a-z0-9][a-z0-9-]{1,62}$/.test(backendId) || !safe(dataset) ||
      !/^[A-Za-z0-9_/-]+$/.test(dataRegionPath) || dataRegionPath.startsWith('/') || dataRegionPath.includes('..')) fail('Unsafe backend or dataset arguments.');
  if (!fs.existsSync(registryPath) || fs.lstatSync(registryPath).isSymbolicLink()) fail('Active registry is missing or symlinked.');
  const registry = JSON.parse(fs.readFileSync(registryPath,'utf8'));
  if (!registry || !Array.isArray(registry.regions)) fail('Active registry has an invalid regions array.');
  const entries = [...registry.regions, ...(registry.crossRegion && typeof registry.crossRegion === 'object' ? [registry.crossRegion] : [])];
  const matches = entries.filter(entry => entry && entry.dataRegionPath === dataRegionPath && entry.enabled !== false);
  if (matches.length === 0) { console.log(JSON.stringify({status:'no-baseline',reason:'backend-not-active'})); process.exit(3); }
  if (matches.length !== 1) fail('Active registry contains an ambiguous backend ID.');
  const entry = matches[0];
  if (!entry.graphVersion || entry.coverageStatus !== 'validated') {
    console.log(JSON.stringify({status:'no-baseline',reason:'active-backend-does-not-match-dataset-or-is-not-validated'}));
    process.exit(3);
  }
  const versionsRoot = path.resolve(dataDir,'versions');
  const targetRoot = path.resolve(versionsRoot);
  if (!targetRoot.startsWith(path.resolve(dataDir)+path.sep)) fail('Invalid data directory.');
  const datasets = fs.readdirSync(versionsRoot,{withFileTypes:true});
  const found = [];
  for (const datasetDir of datasets) {
    if (!datasetDir.isDirectory() || datasetDir.isSymbolicLink()) continue;
    const datasetPath = path.join(versionsRoot,datasetDir.name);
    for (const versionDir of fs.readdirSync(datasetPath,{withFileTypes:true})) {
      if (!versionDir.isDirectory() || versionDir.isSymbolicLink()) continue;
      const manifestPath = path.join(datasetPath,versionDir.name,'manifest.json');
      try {
        const stat=fs.lstatSync(manifestPath);
        if (!stat.isFile() || stat.isSymbolicLink()) continue;
        const manifest=JSON.parse(fs.readFileSync(manifestPath,'utf8'));
        if (manifest.graphVersion===entry.graphVersion && manifest.dataset===dataset &&
            manifest.dataRegionPath===dataRegionPath && manifest.coverageStatus==='validated' &&
            manifest.coverageTest?.status==='passed' && manifest.coverageTest?.testCount>=3) found.push(manifestPath);
      } catch {}
    }
  }
  if (found.length !== 1) fail(found.length ? 'More than one matching active graph manifest was found.' : 'Active graph manifest was not found or failed coverage validation.');
  console.log(JSON.stringify({status:'found',manifestPath:found[0],graphVersion:entry.graphVersion,backendId:entry.id,requestedBackendId:backendId}));
} catch(error) {
  console.error(error.message || String(error));
  process.exit(2);
}
