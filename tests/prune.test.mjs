import assert from 'node:assert/strict';
import { mkdirSync, mkdtempSync, rmSync, symlinkSync, writeFileSync, existsSync, readlinkSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import { test } from 'node:test';
import { pruneDependencies, prunePrebuilds } from '../scripts/prune-dependencies.mjs';

function write(root, relative, content = 'x') {
  const path = join(root, relative);
  mkdirSync(join(path, '..'), { recursive: true });
  writeFileSync(path, content);
}

// Builds a fake dependency tree mirroring pnpm's hoisted layout.
function fixture(t) {
  const root = mkdtempSync(join(tmpdir(), 'dsh-docker-prune-'));
  t.after(() => rmSync(root, { recursive: true, force: true }));
  const modules = join(root, 'runtime', 'node_modules');
  write(root, 'runtime/package.json', '{}');
  write(root, 'runtime/node_modules/node-pty/package.json', '{}');
  write(root, 'runtime/node_modules/node-pty/prebuilds/linux-x64/pty.node', 'host');
  write(root, 'runtime/node_modules/node-pty/prebuilds/linux-x64/spawn-helper', 'host');
  write(root, 'runtime/node_modules/node-pty/prebuilds/win32-x64/conpty.pdb', 'foreign');
  write(root, 'runtime/node_modules/node-pty/prebuilds/darwin-arm64/pty.node', 'foreign');
  write(root, 'runtime/node_modules/agent-browser/package.json', '{}');
  write(root, 'runtime/node_modules/agent-browser/bin/agent-browser.js', 'launcher');
  write(root, 'runtime/node_modules/agent-browser/bin/agent-browser-linux-x64', 'binary');
  write(root, 'runtime/node_modules/@agent-browser/cli-linux-x64-gnu/package.json', '{}');
  write(root, 'runtime/node_modules/@agent-browser/cli-linux-x64-gnu/bin/agent-browser', 'binary');
  write(root, 'runtime/node_modules/@deepseek-ai/libreoffice-kit/package.json', '{}');
  write(root, 'runtime/node_modules/@deepseek-ai/libreoffice-kit/frame-forwarding/prebuilds/darwin-x64/frame-forwarding.node', 'foreign');
  write(root, 'runtime/node_modules/@deepseek-ai/libreoffice-kit/frame-forwarding/prebuilds/win32-arm64/frame-forwarding.node', 'foreign');
  write(root, 'runtime/node_modules/foo/index.js', 'code');
  write(root, 'runtime/node_modules/foo/index.js.map', 'map');
  write(root, 'runtime/node_modules/foo/lib/x.d.ts.map', 'map');
  write(root, 'runtime/node_modules/foo/lib/style.css.map', 'map');
  write(root, 'runtime/node_modules/foo/lib/entry.mjs.map', 'map');
  write(root, 'runtime/node_modules/foo/lib/data.json.map', 'keep');
  write(root, 'runtime/node_modules/foo/lib/linker.map', 'keep');
  write(root, 'runtime/node_modules/@scope/bar/b.cjs.map', 'map');
  write(root, 'runtime/node_modules/.bin/foo', 'symlink target');
  symlinkSync(join(modules, 'foo'), join(modules, '.bin', 'foo-link'));
  write(root, 'outside/leak.js.map', 'must survive');
  symlinkSync(join(root, 'outside'), join(modules, 'foo', 'linked-dir'));
  write(root, 'profiles/web/package.json', '{}');
  write(root, 'profiles/web/node_modules/baz/index.js.map', 'map');
  write(root, 'profiles/web/node_modules/baz/index.js', 'code');
  return root;
}

const options = (root, log = () => {}) => ({
  runtimeRoot: join(root, 'runtime'),
  profileRoot: join(root, 'profiles/web'),
  platform: 'linux',
  arch: 'x64',
  log,
});

test('prunes source maps, foreign prebuilds and duplicate binaries', (t) => {
  const root = fixture(t);
  const lines = [];
  const summary = pruneDependencies({ ...options(root, (line) => lines.push(line)) });
  const modules = join(root, 'runtime', 'node_modules');

  assert.equal(summary.sourceMaps, 6);
  for (const path of ['foo/index.js.map', 'foo/lib/x.d.ts.map', 'foo/lib/style.css.map', 'foo/lib/entry.mjs.map', '@scope/bar/b.cjs.map']) {
    assert.equal(existsSync(join(modules, path)), false, `${path} should be removed`);
  }
  for (const path of ['foo/index.js', 'foo/lib/data.json.map', 'foo/lib/linker.map', '.bin/foo']) {
    assert.equal(existsSync(join(modules, path)), true, `${path} should stay`);
  }
  assert.equal(existsSync(join(root, 'profiles/web/node_modules/baz/index.js.map')), false);
  assert.equal(existsSync(join(root, 'profiles/web/node_modules/baz/index.js')), true);
  assert.equal(existsSync(join(root, 'outside/leak.js.map')), true, 'symlinked directories must not be followed');

  assert.deepEqual(summary.nodePty.sort(), ['darwin-arm64', 'win32-x64']);
  assert.equal(existsSync(join(modules, 'node-pty/prebuilds/linux-x64/pty.node')), true);
  assert.equal(existsSync(join(modules, 'node-pty/prebuilds/linux-x64/spawn-helper')), true);
  assert.deepEqual(summary.kit.sort(), ['darwin-x64', 'win32-arm64']);

  const platformBinary = join(modules, '@agent-browser/cli-linux-x64-gnu/bin/agent-browser');
  assert.equal(readlinkSync(platformBinary), '../../../agent-browser/bin/agent-browser-linux-x64');
  assert.equal(existsSync(platformBinary), true);
  assert.equal(existsSync(join(modules, 'agent-browser/bin/agent-browser-linux-x64')), true);
  assert.deepEqual(lines, [
    'Removed 6 dependency source maps.',
    'Removed node-pty prebuilds for darwin-arm64, win32-x64; kept linux-x64.',
    'Removed libreoffice-kit frame-forwarding prebuilds for darwin-x64, win32-arm64.',
    'Deduplicated the agent-browser platform executable.',
  ]);
});

test('refuses to prune node-pty prebuilds without a host binary', (t) => {
  const root = fixture(t);
  rmSync(join(root, 'runtime/node_modules/node-pty/prebuilds/linux-x64'), { recursive: true });
  assert.throws(() => pruneDependencies(options(root)), /no pty\.node for linux-x64/);
  assert.equal(existsSync(join(root, 'runtime/node_modules/node-pty/prebuilds/win32-x64')), true, 'nothing is removed on failure');
});

test('refuses to deduplicate differing agent-browser binaries', (t) => {
  const root = fixture(t);
  write(root, 'runtime/node_modules/@agent-browser/cli-linux-x64-gnu/bin/agent-browser', 'different');
  assert.throws(() => pruneDependencies(options(root)), /binaries differ/);
  assert.equal(existsSync(join(root, 'runtime/node_modules/@agent-browser/cli-linux-x64-gnu/bin/agent-browser')), true);
});

test('explains a missing agent-browser postinstall result', (t) => {
  const root = fixture(t);
  rmSync(join(root, 'runtime/node_modules/agent-browser/bin/agent-browser-linux-x64'));
  assert.throws(() => pruneDependencies(options(root)), /postinstall did not run.*allowBuilds/s);
});

test('skips an absent libreoffice-kit prebuilds directory', (t) => {
  const root = fixture(t);
  rmSync(join(root, 'runtime/node_modules/@deepseek-ai/libreoffice-kit/frame-forwarding'), { recursive: true });
  const summary = pruneDependencies(options(root));
  assert.deepEqual(summary.kit, []);
});

test('prunePrebuilds keeps the host directory and unrelated files', (t) => {
  const root = mkdtempSync(join(tmpdir(), 'dsh-docker-prebuilds-'));
  t.after(() => rmSync(root, { recursive: true, force: true }));
  write(root, 'linux-arm64/pty.node');
  write(root, 'linux-x64/pty.node');
  write(root, 'README.md');
  assert.deepEqual(prunePrebuilds(root, 'linux-arm64', { requiredFile: 'pty.node' }), ['linux-x64']);
  assert.equal(existsSync(join(root, 'README.md')), true);
  assert.throws(() => prunePrebuilds(root, 'darwin-x64', { requiredFile: 'pty.node' }), /no pty\.node for darwin-x64/);
  assert.deepEqual(prunePrebuilds(join(root, 'missing'), 'linux-arm64', { optional: true }), []);
});
