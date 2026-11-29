import { createRequire } from 'node:module';
import { existsSync, readFileSync, readdirSync, rmSync, symlinkSync } from 'node:fs';
import { dirname, join, relative } from 'node:path';
import { pathToFileURL } from 'node:url';

// Remove debugging metadata while retaining sources, types and runtime assets.
export function pruneSourceMaps(directory) {
  let count = 0;
  for (const entry of readdirSync(directory, { withFileTypes: true })) {
    const path = join(directory, entry.name);
    if (entry.isDirectory()) {
      count += pruneSourceMaps(path);
    } else if (entry.isFile() && /\.(?:[cm]?js|css|d\.[cm]?ts)\.map$/.test(entry.name)) {
      rmSync(path);
      count++;
    }
  }
  return count;
}

// Packages such as node-pty ship every platform in prebuilds/<platform>-<arch>/.
// Native loaders resolve exactly that directory name, so the others are dead weight.
export function prunePrebuilds(prebuilds, host, { requiredFile, optional = false } = {}) {
  if (!existsSync(prebuilds)) {
    if (optional) return [];
    throw new Error(`Missing prebuilds directory: ${prebuilds}`);
  }
  if (requiredFile && !existsSync(join(prebuilds, host, requiredFile))) {
    throw new Error(`${prebuilds} has no ${requiredFile} for ${host}; pruning would break the native module.`);
  }
  const removed = [];
  for (const entry of readdirSync(prebuilds, { withFileTypes: true })) {
    if (entry.isDirectory() && entry.name !== host) {
      rmSync(join(prebuilds, entry.name), { recursive: true });
      removed.push(entry.name);
    }
  }
  return removed;
}

// agent-browser's postinstall hard-links the platform package's executable into
// its own bin/, where the bundled skills are found relative to the executable.
// Keep that copy and point the platform package's bin back to it.
export function dedupeAgentBrowser(runtimeRequire, platform, arch) {
  const platformPackage = `@agent-browser/cli-${platform}-${arch}-gnu`;
  const browser = dirname(runtimeRequire.resolve('agent-browser/package.json'));
  const browserBinary = join(browser, 'bin', `agent-browser-${platform}-${arch}`);
  const platformBinary = join(dirname(runtimeRequire.resolve(`${platformPackage}/package.json`)), 'bin', 'agent-browser');
  if (!existsSync(browserBinary)) {
    throw new Error(
      `${browserBinary} is missing: the agent-browser postinstall did not run. `
      + 'Check that core/pnpm-workspace.yaml still lists agent-browser under allowBuilds.',
    );
  }
  if (!existsSync(platformBinary)) {
    throw new Error(`${platformBinary} is missing: the agent-browser platform package is incomplete.`);
  }
  if (!readFileSync(browserBinary).equals(readFileSync(platformBinary))) {
    throw new Error('The agent-browser binaries differ; cannot deduplicate them.');
  }
  rmSync(platformBinary);
  symlinkSync(relative(dirname(platformBinary), browserBinary), platformBinary);
  if (!existsSync(platformBinary)) {
    throw new Error(`The agent-browser symlink ${platformBinary} does not resolve to ${browserBinary}.`);
  }
  return platformBinary;
}

export function pruneDependencies({
  runtimeRoot = '/opt/dsh',
  profileRoot = '/opt/dsh-seed/profiles/web',
  platform = process.platform,
  arch = process.arch,
  log = console.log,
} = {}) {
  const runtimeRequire = createRequire(join(runtimeRoot, 'package.json'));
  const host = `${platform}-${arch}`;

  const sourceMaps = pruneSourceMaps(join(runtimeRoot, 'node_modules')) + pruneSourceMaps(join(profileRoot, 'node_modules'));
  log(`Removed ${sourceMaps} dependency source maps.`);

  const nodePtyPrebuilds = join(dirname(runtimeRequire.resolve('node-pty/package.json')), 'prebuilds');
  const nodePty = prunePrebuilds(nodePtyPrebuilds, host, { requiredFile: 'pty.node' });
  log(`Removed node-pty prebuilds for ${nodePty.join(', ')}; kept ${host}.`);

  // The LibreOffice Kit frame-forwarding binding only has macOS and Windows
  // prebuilds; Linux never loads it, so drop them without requiring a host copy.
  const kitRoot = dirname(runtimeRequire.resolve('@deepseek-ai/libreoffice-kit/package.json'));
  const kit = prunePrebuilds(join(kitRoot, 'frame-forwarding', 'prebuilds'), host, { optional: true });
  if (kit.length > 0) log(`Removed libreoffice-kit frame-forwarding prebuilds for ${kit.join(', ')}.`);

  dedupeAgentBrowser(runtimeRequire, platform, arch);
  log('Deduplicated the agent-browser platform executable.');
  return { sourceMaps, nodePty, kit };
}

if (process.argv[1] && import.meta.url === pathToFileURL(process.argv[1]).href) {
  pruneDependencies();
}
