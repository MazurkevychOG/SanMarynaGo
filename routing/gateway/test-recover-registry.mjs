import test from 'node:test';
import assert from 'node:assert/strict';
import { mkdtemp, readFile, writeFile, readdir, rm } from 'node:fs/promises';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import { recoverRegistry } from './recover-registry.mjs';

test('dry-run reports a stale post-reboot promotion lock and abandoned temp file', async () => {
  const dir = await mkdtemp(join(tmpdir(), 'smg-recover-dry-'));
  const registryPath = join(dir, 'regions.json');
  try {
    await writeFile(registryPath, JSON.stringify({ regions: [] }));
    await writeFile(registryPath + '.lock', JSON.stringify({ pid: process.pid, bootId: 'previous-host-boot' }));
    await writeFile(registryPath + '.next-123456789', '{"regions":[]}');
    const result = await recoverRegistry({ registryPath });
    assert.equal(result.mode, 'dry-run');
    assert.equal(result.actions.length, 2);
    assert.ok((await readdir(dir)).includes('regions.json.lock'));
    assert.ok((await readdir(dir)).includes('regions.json.next-123456789'));
  } finally { await rm(dir, { recursive: true, force: true }); }
});

test('apply removes only verified stale locks and temp files, preserving backups and registry', async () => {
  const dir = await mkdtemp(join(tmpdir(), 'smg-recover-apply-'));
  const registryPath = join(dir, 'regions.json');
  const original = JSON.stringify({ regions: [] });
  try {
    await writeFile(registryPath, original);
    await writeFile(registryPath + '.lock', JSON.stringify({ pid: process.pid, bootId: 'previous-host-boot' }));
    await writeFile(registryPath + '.next-123456789', '{"regions":[]}');
    await writeFile(registryPath + '.backup-kept', original);
    const result = await recoverRegistry({ registryPath, apply: true });
    assert.equal(result.actions.length, 2);
    const files = await readdir(dir);
    assert.ok(files.includes('regions.json'));
    assert.ok(files.includes('regions.json.backup-kept'));
    assert.ok(!files.includes('regions.json.lock'));
    assert.ok(!files.includes('regions.json.next-123456789'));
    assert.equal(await readFile(registryPath, 'utf8'), original);
  } finally { await rm(dir, { recursive: true, force: true }); }
});

test('refuses recovery while a same-boot promotion process is alive', async () => {
  const dir = await mkdtemp(join(tmpdir(), 'smg-recover-active-'));
  const registryPath = join(dir, 'regions.json');
  try {
    await writeFile(registryPath, JSON.stringify({ regions: [] }));
    await writeFile(registryPath + '.lock', JSON.stringify({ pid: process.pid }));
    await assert.rejects(recoverRegistry({ registryPath }), /Promotion is still active/);
    assert.ok((await readdir(dir)).includes('regions.json.lock'));
  } finally { await rm(dir, { recursive: true, force: true }); }
});

test('refuses to recover an invalid registry or malformed promotion lock', async () => {
  const dir = await mkdtemp(join(tmpdir(), 'smg-recover-invalid-'));
  const registryPath = join(dir, 'regions.json');
  try {
    await writeFile(registryPath, '{"regions":');
    await assert.rejects(recoverRegistry({ registryPath }));
    await writeFile(registryPath, JSON.stringify({ regions: [] }));
    await writeFile(registryPath + '.lock', 'not-json');
    await assert.rejects(recoverRegistry({ registryPath }), /metadata is invalid/);
  } finally { await rm(dir, { recursive: true, force: true }); }
});
