#!/usr/bin/env node
import { open, readFile, readdir, unlink } from 'node:fs/promises';
import { dirname, basename, join } from 'node:path';
import { pathToFileURL } from 'node:url';

async function bootId() {
  return (await readFile('/proc/sys/kernel/random/boot_id', 'utf8').catch(() => '')).trim() || null;
}

function parseLock(raw) {
  try {
    const value = JSON.parse(raw);
    if (!Number.isSafeInteger(value.pid) || value.pid < 1) return null;
    return value;
  } catch { return null; }
}

function processIsAlive(pid) {
  try { process.kill(pid, 0); return true; }
  catch (error) { return error.code === 'EPERM'; }
}

async function inspectOwner(path, currentBootId) {
  let raw;
  try { raw = await readFile(path, 'utf8'); }
  catch (error) { if (error.code === 'ENOENT') return { state: 'missing' }; throw error; }
  const owner = parseLock(raw);
  if (!owner) return { state: 'unknown', reason: 'lock metadata is missing or invalid' };
  if (owner.bootId && currentBootId && owner.bootId !== currentBootId) {
    return { state: 'stale', reason: 'created during a previous host boot', owner };
  }
  if (!processIsAlive(owner.pid)) return { state: 'stale', reason: 'owner process is no longer running', owner };
  return { state: 'active', reason: 'owner process is still running', owner };
}

export async function recoverRegistry({ registryPath, apply = false }) {
  const recoveryLockPath = registryPath + '.recovery.lock';
  const promotionLockPath = registryPath + '.lock';
  let recoveryHandle;
  try {
    recoveryHandle = await open(recoveryLockPath, 'wx', 0o600);
    await recoveryHandle.writeFile(JSON.stringify({ pid: process.pid, bootId: await bootId(), startedAt: new Date().toISOString() }) + '\n');
  } catch (error) {
    if (recoveryHandle) {
      await recoveryHandle.close().catch(() => {});
      await unlink(recoveryLockPath).catch(() => {});
    }
    if (error.code === 'EEXIST') throw new Error('Another registry recovery is active, or a stale recovery lock needs manual review: ' + recoveryLockPath);
    throw error;
  }

  try {
    const registry = JSON.parse(await readFile(registryPath, 'utf8'));
    if (!registry || !Array.isArray(registry.regions)) throw new Error('Registry structure is invalid; recovery stopped.');
    const currentBootId = await bootId();
    const promotion = await inspectOwner(promotionLockPath, currentBootId);
    if (promotion.state === 'active') throw new Error('Promotion is still active; recovery refused to touch registry files.');
    if (promotion.state === 'unknown') throw new Error('Promotion lock metadata is invalid; inspect it manually before recovery.');
    const directory = dirname(registryPath);
    const prefix = basename(registryPath) + '.next-';
    const files = (await readdir(directory)).filter(name => name.startsWith(prefix));
    const staleTemps = [];
    for (const name of files) {
      const match = name.slice(prefix.length).match(/^(\d+)$/);
      if (!match) continue;
      const pid = Number(match[1]);
      if (!Number.isSafeInteger(pid) || pid < 1) continue;
      const dead = promotion.state === 'stale' && promotion.reason === 'created during a previous host boot'
        ? true : !processIsAlive(pid);
      if (dead) staleTemps.push(join(directory, name));
    }
    const actions = [];
    if (promotion.state === 'stale') actions.push({ path: promotionLockPath, reason: promotion.reason });
    for (const path of staleTemps) actions.push({ path, reason: 'temporary registry file owned by a stopped process' });
    if (apply) {
      for (const item of actions) await unlink(item.path);
    }
    return { mode: apply ? 'apply' : 'dry-run', registryValid: true, promotionLock: promotion.state, actions };
  } finally {
    await recoveryHandle.close().catch(() => {});
    await unlink(recoveryLockPath).catch(() => {});
  }
}

async function main() {
  const args = process.argv.slice(2);
  const apply = args.includes('--apply');
  const positional = args.filter(value => value !== '--apply');
  if (positional.length !== 1) throw new Error('Usage: node recover-registry.mjs PATH/regions.json [--apply]');
  const result = await recoverRegistry({ registryPath: positional[0], apply });
  process.stdout.write(JSON.stringify(result, null, 2) + '\n');
  if (!apply) process.stdout.write('Dry-run only. Add --apply to remove only verified stale lock/temp files. Backups are never deleted.\n');
}

if (process.argv[1] && import.meta.url === pathToFileURL(process.argv[1]).href) {
  main().catch(error => { process.stderr.write(error.message + '\n'); process.exitCode = 1; });
}
