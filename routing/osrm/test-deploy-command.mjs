import { readFile } from 'node:fs/promises';

const path = new URL('./deploy-region-candidate.sh', import.meta.url);
const source = await readFile(path, 'utf8');
const lines = source.split(/\r?\n/);
const start = lines.findIndex(line => line.startsWith('docker run -d --name '));
const end = lines.findIndex((line, index) => index > start && line.trimStart().startsWith('osrm-routed '));

if (start < 0 || end <= start) {
  throw new Error('Could not locate the candidate Docker run command.');
}

for (let index = start; index < end; index += 1) {
  const line = lines[index];
  if (!line.endsWith('\\') || line.endsWith('\\\\')) {
    throw new Error(`Docker command line ${index + 1} must end with exactly one continuation backslash.`);
  }
}

if (lines[end].endsWith('\\')) {
  throw new Error(`Final Docker command line ${end + 1} must not end with a continuation backslash.`);
}

process.stdout.write('OSRM candidate Docker command continuation test passed.\\n');
