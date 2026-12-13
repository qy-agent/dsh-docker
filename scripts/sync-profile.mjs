import { spawnSync } from 'node:child_process';
import { createHash, randomUUID } from 'node:crypto';
import { cpSync, existsSync, lstatSync, mkdtempSync, readFileSync, renameSync, rmSync, writeFileSync } from 'node:fs';
import { createRequire } from 'node:module';
import { basename, dirname, join, resolve } from 'node:path';
import { isDeepStrictEqual } from 'node:util';

const stateName = '.dsh-docker-plugins.json';
const backupMarker = '.dsh-docker-image-backup';
const copyOptions = { recursive: true, dereference: false, verbatimSymlinks: true, preserveTimestamps: true };

function readJson(path) {
  return JSON.parse(readFileSync(path, 'utf8'));
}

function atomicWrite(path, contents) {
  const temporary = `${path}.${randomUUID()}.tmp`;
  try {
    writeFileSync(temporary, contents, { mode: 0o600, flag: 'wx' });
    renameSync(temporary, path);
  } finally {
    rmSync(temporary, { force: true });
  }
}

function writeJson(path, value) {
  atomicWrite(path, JSON.stringify(value, null, 2) + '\n');
}

function transactionPaths(profile) {
  const parent = dirname(profile);
  return {
    parent,
    journal: join(parent, '.web-image-update.json'),
    backup: join(parent, '.web-image-backup'),
  };
}

// The entrypoint holds the profile lock for recovery, initialization and sync.
function recover(profile) {
  const { parent, journal, backup } = transactionPaths(profile);
  if (!existsSync(journal)) return;
  const pending = readJson(journal);
  if (pending.format !== 1 || !['preparing', 'publishing'].includes(pending.phase)
      || typeof pending.staging !== 'string' || !/^\.web-image-update-[A-Za-z0-9]+$/.test(pending.staging)) {
    throw new Error(`Invalid plugin update journal; repair ${journal} before restarting.`);
  }
  const staging = join(parent, pending.staging);
  if (pending.phase === 'publishing' && existsSync(backup)) {
    rmSync(profile, { recursive: true, force: true });
    renameSync(backup, profile);
    rmSync(join(profile, backupMarker), { force: true });
  } else if (!existsSync(profile)) {
    throw new Error(`Cannot recover the plugin update: the original profile is missing (${profile}).`);
  }
  rmSync(staging, { recursive: true, force: true });
  rmSync(journal);
  console.log('dsh-docker: recovered an interrupted plugin update; kept the original web profile.');
}

function sameDependencies(left = {}, right = {}) {
  const names = Object.keys(left).sort();
  return names.length === Object.keys(right).length && names.every((name) => left[name] === right[name]);
}

function optionalFile(path) {
  return existsSync(path) ? readFileSync(path) : undefined;
}

function sameFile(left, right) {
  const a = optionalFile(left);
  const b = optionalFile(right);
  return a === undefined ? b === undefined : b !== undefined && a.equals(b);
}

function workspaceUpdate(profile, seed) {
  const original = optionalFile(join(profile, 'pnpm-workspace.yaml'));
  const bundled = optionalFile(join(seed, 'pnpm-workspace.yaml'));
  if (original === undefined) return { matches: bundled === undefined, contents: bundled };
  if (bundled === undefined) return { matches: false };
  if (original.equals(bundled)) return { matches: true };
  const yaml = createRequire('/opt/dsh/package.json')('js-yaml');
  const current = yaml.load(original.toString('utf8'));
  const defaults = yaml.load(bundled.toString('utf8'));
  const { minimumReleaseAgeExclude: oldExcludes = [], ...currentSettings } = current;
  const { minimumReleaseAgeExclude: imageExcludes = [], ...imageSettings } = defaults;
  if (!Array.isArray(oldExcludes) || !Array.isArray(imageExcludes)) {
    throw new Error('pnpm minimumReleaseAgeExclude must be an array.');
  }
  const excludes = [...new Set([...oldExcludes, ...imageExcludes])];
  return {
    matches: isDeepStrictEqual(currentSettings, imageSettings),
    contents: excludes.length === oldExcludes.length ? undefined : yaml.dump({
      ...current, minimumReleaseAgeExclude: excludes,
    }, { lineWidth: -1, noRefs: true }),
  };
}

function canReuseSeed(profile, seed, manifest, defaults, workspaceMatches) {
  if (!sameDependencies(manifest.dependencies, defaults.dependencies)) return false;
  for (const key of ['devDependencies', 'optionalDependencies', 'peerDependencies', 'bundledDependencies',
    'scripts', 'pnpm', 'overrides', 'resolutions', 'workspaces']) {
    if (manifest[key] !== undefined && Object.keys(manifest[key]).length > 0) return false;
  }
  return existsSync(join(seed, 'pnpm-lock.yaml'))
    && workspaceMatches
    && ['.npmrc', '.pnpmfile.cjs', 'pnpmfile.cjs'].every((name) => !existsSync(join(profile, name)));
}

function installedVersion(profile, name) {
  const path = join(profile, 'node_modules', name, 'package.json');
  return existsSync(path) ? readJson(path).version : undefined;
}

function synchronize(profile, seed) {
  const enabled = process.env.DSH_SYNC_PLUGINS ?? '1';
  if (!['0', '1'].includes(enabled)) throw new Error('DSH_SYNC_PLUGINS must be 0 or 1.');
  if (enabled === '0') return;

  const defaults = readJson(join(seed, 'package.json'));
  const targets = Object.fromEntries(Object.entries(defaults.dependencies ?? {}).sort(([a], [b]) => a.localeCompare(b)));
  for (const [name, version] of Object.entries(targets)) {
    if (!/^(?:@[\w.-]+\/)?[\w.-]+$/.test(name) || typeof version !== 'string'
        || !/^\d+\.\d+\.\d+(?:-[\w.-]+)?(?:\+[\w.-]+)?$/.test(version)) {
      throw new Error(`The image must pin an exact version for its managed plugin: ${name}.`);
    }
  }
  const signature = createHash('sha256').update(JSON.stringify({ targets, platform: process.platform, arch: process.arch }))
    .update(optionalFile(join(seed, 'pnpm-lock.yaml')) ?? '').digest('hex');
  const state = { format: 1, signature, plugins: targets, platform: process.platform, arch: process.arch };
  const statePath = join(profile, stateName);
  const previous = existsSync(statePath) ? readJson(statePath) : undefined;
  if (previous?.format === 1 && previous.signature === signature) return;

  const manifest = readJson(join(profile, 'package.json'));
  const next = structuredClone(manifest);
  const selected = [];
  for (const [name, version] of Object.entries(targets)) {
    // Respect removals and the user's bundle enable/disable list.
    const section = ['dependencies', 'optionalDependencies', 'devDependencies'].find((key) => Object.hasOwn(manifest[key] ?? {}, name));
    if (section === undefined) continue;
    next[section][name] = version;
    selected.push({ name, version, section });
  }
  const changed = selected.some(({ name, version, section }) => manifest[section][name] !== version
    || installedVersion(profile, name) !== version);
  if (selected.length === 0 || (!previous && !changed)) {
    writeJson(statePath, state);
    return;
  }
  if (!lstatSync(profile).isDirectory()
      || (existsSync(join(profile, 'node_modules')) && lstatSync(join(profile, 'node_modules')).isSymbolicLink())) {
    throw new Error('Automatic plugin updates require real profile and node_modules directories; use DSH_SYNC_PLUGINS=0 for linked profiles.');
  }

  const { parent, journal, backup } = transactionPaths(profile);
  const staging = mkdtempSync(join(parent, '.web-image-update-'));
  console.log(`dsh-docker: synchronizing image-managed plugins: ${selected.map(({ name, version }) => `${name}@${version}`).join(', ')}.`);
  try {
    writeJson(journal, { format: 1, phase: 'preparing', staging: basename(staging) });
    cpSync(profile, staging, copyOptions);
    writeJson(join(staging, 'package.json'), next);
    const workspace = workspaceUpdate(profile, seed);
    if (workspace.contents !== undefined) atomicWrite(join(staging, 'pnpm-workspace.yaml'), workspace.contents);
    if (canReuseSeed(profile, seed, next, defaults, workspace.matches)) {
      rmSync(join(staging, 'node_modules'), { recursive: true, force: true });
      cpSync(join(seed, 'node_modules'), join(staging, 'node_modules'), copyOptions);
      atomicWrite(join(staging, 'pnpm-lock.yaml'), readFileSync(join(seed, 'pnpm-lock.yaml')));
      console.log('dsh-docker: reused the preinstalled image dependencies without downloading packages.');
    } else {
      // Materialize install-owned files so a symlink cannot change the live profile.
      for (const name of ['pnpm-lock.yaml', 'pnpm-workspace.yaml']) {
        const path = join(staging, name);
        if (existsSync(path) && lstatSync(path).isSymbolicLink()) atomicWrite(path, readFileSync(path));
      }
      const result = spawnSync('pnpm', ['--dir', staging, 'install', '--prod=false', '--no-frozen-lockfile', '--prefer-offline'], {
        stdio: 'inherit', env: { ...process.env, CI: 'true' }, timeout: 300_000,
      });
      if (result.error || result.status !== 0) {
        throw new Error(`Plugin installation failed (${result.error?.message ?? result.signal ?? result.status}); the original profile was preserved.`);
      }
    }
    for (const { name, version } of selected) {
      if (installedVersion(staging, name) !== version) throw new Error(`The updated profile did not install ${name}@${version}.`);
    }
    if (JSON.stringify(readJson(join(staging, 'package.json'))) !== JSON.stringify(next)
        || !sameFile(join(profile, 'cordis.patch.yml'), join(staging, 'cordis.patch.yml'))) {
      throw new Error('The installer changed user configuration; the original profile was preserved.');
    }
    writeJson(join(staging, stateName), state);
    if (existsSync(backup)) {
      if (!existsSync(join(backup, backupMarker))) throw new Error(`Refusing to replace an unrecognized backup directory: ${backup}.`);
      rmSync(backup, { recursive: true });
    }
    writeJson(journal, { format: 1, phase: 'publishing', staging: basename(staging) });
    renameSync(profile, backup);
    atomicWrite(join(backup, backupMarker), 'dsh-docker image plugin backup\n');
    renameSync(staging, profile);
    rmSync(journal);
    console.log(`dsh-docker: image-managed plugins updated; previous profile saved in ${backup}.`);
  } catch (error) {
    recover(profile);
    throw error;
  } finally {
    rmSync(staging, { recursive: true, force: true });
  }
}

try {
  const [action, profile, seed] = process.argv.slice(2);
  if (!profile || !['recover', 'sync'].includes(action) || (action === 'sync' && !seed)) {
    throw new Error('Usage: sync-profile.mjs recover <profile> | sync <profile> <seed>.');
  }
  if (action === 'recover') recover(resolve(profile));
  else synchronize(resolve(profile), resolve(seed));
} catch (error) {
  process.stderr.write(`dsh-docker: ${error.message}\n`);
  process.exitCode = 1;
}
