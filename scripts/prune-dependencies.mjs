import { createRequire } from 'node:module';
import { existsSync, readFileSync, readdirSync, rmSync, symlinkSync } from 'node:fs';
import { dirname, join, relative } from 'node:path';

const runtimeRequire = createRequire('/opt/dsh/package.json');
const modules = '/opt/dsh/node_modules';
const profileModules = '/opt/dsh-seed/profiles/web/node_modules';

// Remove debugging metadata while retaining sources, types and runtime assets.
function pruneSourceMaps(directory) {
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

const sourceMaps = pruneSourceMaps(modules) + pruneSourceMaps(profileModules);
console.log(`Removed ${sourceMaps} dependency source maps.`);

// node-pty ships Windows/macOS and both Linux architectures in one package.
const nodePty = dirname(runtimeRequire.resolve('node-pty/package.json'));
const prebuilds = join(nodePty, 'prebuilds');
const host = `${process.platform}-${process.arch}`;
if (!existsSync(join(prebuilds, host, 'pty.node'))) {
  throw new Error(`node-pty has no prebuilt terminal for ${host}.`);
}
for (const entry of readdirSync(prebuilds, { withFileTypes: true })) {
  if (entry.isDirectory() && entry.name !== host) {
    rmSync(join(prebuilds, entry.name), { recursive: true });
  }
}
console.log(`Kept node-pty prebuilds for ${host}.`);

// Keep the executable in agent-browser/bin: it finds bundled skills relative
// to its own location. Point the identical platform-package copy back to it.
const browser = dirname(runtimeRequire.resolve('agent-browser/package.json'));
const platformPackage = `@agent-browser/cli-linux-${process.arch}-gnu`;
const platformBinary = join(dirname(runtimeRequire.resolve(`${platformPackage}/package.json`)), 'bin', 'agent-browser');
const browserBinary = join(browser, 'bin', `agent-browser-linux-${process.arch}`);
if (!readFileSync(browserBinary).equals(readFileSync(platformBinary))) {
  throw new Error('The agent-browser binaries differ; cannot deduplicate them.');
}
rmSync(platformBinary);
symlinkSync(relative(dirname(platformBinary), browserBinary), platformBinary);
console.log('Deduplicated the agent-browser platform executable.');
