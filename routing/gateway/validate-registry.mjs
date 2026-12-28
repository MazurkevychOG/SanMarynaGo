#!/usr/bin/env node
import { readFile } from 'node:fs/promises';
import { pathToFileURL } from 'node:url';

const REQUIRED_PRODUCTION_FIELDS = ['dataSource','dataRegionPath','osmDataTimestamp','graphVersion','graphBuiltAt','coverageStatus','smokeTest','healthCheckCoordinate'];

export function validateRegistry(registry, { strict = false } = {}) {
  const errors = [];
  const warnings = [];
  if (!registry || typeof registry !== 'object' || Array.isArray(registry)) {
    return { errors: ['Registry root must be a JSON object.'], warnings };
  }
  if (!Array.isArray(registry.regions)) errors.push('"regions" must be an array.');
  const regions = Array.isArray(registry.regions) ? registry.regions : [];
  if (registry.crossRegion !== undefined && registry.crossRegion !== null &&
      (typeof registry.crossRegion !== 'object' || Array.isArray(registry.crossRegion))) {
    errors.push('"crossRegion" must be an object or null.');
  }
  const entries = [...regions.map((entry, index) => ({ entry, label: `regions[${index}]` }))];
  if (registry.crossRegion && typeof registry.crossRegion === 'object' && !Array.isArray(registry.crossRegion)) {
    entries.push({ entry: registry.crossRegion, label: 'crossRegion' });
  }
  const ids = new Set();
  let enabledCount = 0;

  for (const { entry, label } of entries) {
    if (!entry || typeof entry !== 'object' || Array.isArray(entry)) {
      errors.push(`${label} must be an object.`);
      continue;
    }
    if (typeof entry.id !== 'string' || !/^[a-z0-9][a-z0-9-]{1,62}$/.test(entry.id)) {
      errors.push(`${label}.id must be 2-63 lowercase letters, digits or hyphens.`);
    } else if (ids.has(entry.id)) {
      errors.push(`Duplicate backend id: ${entry.id}.`);
    } else ids.add(entry.id);

    let parsedUrl;
    try { parsedUrl = new URL(entry.baseUrl); } catch {}
    if (!parsedUrl || parsedUrl.protocol !== 'https:' || parsedUrl.username || parsedUrl.password ||
        parsedUrl.search || parsedUrl.hash) {
      errors.push(`${label}.baseUrl must be an HTTPS URL without credentials, query or fragment.`);
    } else if (parsedUrl.hostname.endsWith('.example') || parsedUrl.hostname === 'example.com') {
      warnings.push(`${label}.baseUrl is a placeholder domain.`);
      if (strict && entry.enabled !== false) errors.push(`${label}.baseUrl must not use a placeholder domain in strict mode.`);
    }

    const b = entry.bounds;
    if (!Array.isArray(b) || b.length !== 4 || !b.every(Number.isFinite)) {
      errors.push(`${label}.bounds must be [west, south, east, north] numeric coordinates.`);
    } else {
      const [west, south, east, north] = b;
      if (west < -180 || west > 180 || east < -180 || east > 180 ||
          south < -90 || south > 90 || north < -90 || north > 90 || south > north) {
        errors.push(`${label}.bounds contains out-of-range coordinates or inverted latitude bounds.`);
      }
    }
    if (entry.enabled !== undefined && typeof entry.enabled !== 'boolean') {
      errors.push(`${label}.enabled must be boolean when supplied.`);
    }
    if (entry.enabled !== false) {
      enabledCount++;
      for (const field of REQUIRED_PRODUCTION_FIELDS) {
        if (entry[field] === undefined || entry[field] === null || entry[field] === '') {
          const message = `${label} is missing production metadata: ${field}.`;
          if (strict) errors.push(message); else warnings.push(message);
        }
      }
      if (entry.coverageStatus !== undefined && !['unverified','validated'].includes(entry.coverageStatus)) {
        errors.push(`${label}.coverageStatus must be unverified or validated.`);
      }
      if (strict && entry.coverageStatus !== 'validated') {
        errors.push(`${label}.coverageStatus must be validated in strict mode.`);
      }
      for (const field of ['osmDataTimestamp','graphBuiltAt']) {
        if (entry[field] !== undefined && Number.isNaN(Date.parse(entry[field]))) {
          errors.push(`${label}.${field} must be a valid date/time string.`);
        }
      }
      if (entry.smokeTest !== undefined) {
        const smoke = entry.smokeTest;
        if (!smoke || typeof smoke !== 'object' || smoke.status !== 'passed' ||
            Number.isNaN(Date.parse(smoke.checkedAt)) ||
            !Array.isArray(smoke.coordinate) || smoke.coordinate.length !== 2 ||
            !smoke.coordinate.every(Number.isFinite)) {
          errors.push(`${label}.smokeTest must contain status=passed, a valid checkedAt and [lon,lat] coordinate.`);
        } else if (Array.isArray(b) && b.length === 4) {
          const [lon, lat] = smoke.coordinate;
          const [west, south, east, north] = b;
          const inLon = west <= east ? lon >= west && lon <= east : lon >= west || lon <= east;
          if (!inLon || lat < south || lat > north) errors.push(`${label}.smokeTest.coordinate must be inside backend bounds.`);
        }
      }
      if (entry.healthCheckCoordinate !== undefined) {
        const c = entry.healthCheckCoordinate;
        if (!Array.isArray(c) || c.length !== 2 || !c.every(Number.isFinite) ||
            c[0] < -180 || c[0] > 180 || c[1] < -90 || c[1] > 90) {
          errors.push(`${label}.healthCheckCoordinate must be [lon,lat] within global coordinate ranges.`);
        } else if (Array.isArray(b) && b.length === 4) {
          const [west, south, east, north] = b;
          const inLon = west <= east ? c[0] >= west && c[0] <= east : c[0] >= west || c[0] <= east;
          if (!inLon || c[1] < south || c[1] > north) errors.push(`${label}.healthCheckCoordinate must be inside backend bounds.`);
        }
      }
    }
  }
  if (enabledCount === 0) warnings.push('No enabled routing backends are configured; route requests will return NoRoutingCoverage.');
  return { errors, warnings };
}

async function main() {
  const args = process.argv.slice(2);
  const strict = args.includes('--strict');
  const file = args.find(arg => arg !== '--strict') || new URL('./regions.json', import.meta.url);
  const content = await readFile(file, 'utf8');
  const result = validateRegistry(JSON.parse(content), { strict });
  for (const warning of result.warnings) process.stdout.write('WARN: ' + warning + '\n');
  for (const error of result.errors) process.stderr.write('ERROR: ' + error + '\n');
  if (result.errors.length) {
    process.stderr.write(`Registry validation failed with ${result.errors.length} error(s).\n`);
    process.exitCode = 1;
  } else process.stdout.write(`Registry validation passed (${strict ? 'strict' : 'development'} mode).\n`);
}

if (process.argv[1] && import.meta.url === pathToFileURL(process.argv[1]).href) {
  main().catch(error => { process.stderr.write(error.message + '\n'); process.exitCode = 1; });
}
