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
  const dataRoot = path.resolve(dataDir);
  if (fs.lstatSync(dataRoot).isSymbolicLink() || !fs.statSync(dataRoot).isDirectory()) fail('OSRM data root must be a real directory.');
  const versionsRoot = path.join(dataRoot,'versions');
  if (!fs.existsSync(versionsRoot) || fs.lstatSync(versionsRoot).isSymbolicLink() || !fs.statSync(versionsRoot).isDirectory()) fail('OSRM versions directory is missing or unsafe.');
  const datasetRoot = path.join(versionsRoot,dataset);
  if (!fs.existsSync(datasetRoot) || fs.lstatSync(datasetRoot).isSymbolicLink() || !fs.statSync(datasetRoot).isDirectory()) fail('Dataset graph directory is missing or unsafe.');
  const found = [];
  for (const versionDir of fs.readdirSync(datasetRoot,{withFileTypes:true})) {
    if (!versionDir.isDirectory() || versionDir.isSymbolicLink()) continue;
    const manifestPath = path.join(datasetRoot,versionDir.name,'manifest.json');
    try {
      const stat=fs.lstatSync(manifestPath);
      if (!stat.isFile() || stat.isSymbolicLink()) continue;
      const manifest=JSON.parse(fs.readFileSync(manifestPath,'utf8'));
      if (manifest.graphVersion===entry.graphVersion && manifest.dataset===dataset &&
          manifest.dataRegionPath===dataRegionPath && manifest.coverageStatus==='validated' &&
          manifest.coverageTest?.status==='passed' && manifest.coverageTest?.testCount>=3 &&
          ['urban','rural','inter-settlement'].every(type => manifest.coverageTest?.requiredTypes?.includes(type))) found.push(manifestPath);
    } catch {}
  }
  if (found.length !== 1) fail(found.length ? 'More than one matching active graph manifest was found.' : 'Active graph manifest was not found or failed coverage validation.');
  console.log(JSON.stringify({status:'found',manifestPath:found[0],graphVersion:entry.graphVersion,backendId:entry.id,requestedBackendId:backendId}));
} catch(error) {
  console.error(error.message || String(error));
  process.exit(2);
}
