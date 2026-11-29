// Exercise the native terminal after pruning foreign-platform prebuilds.
import assert from 'node:assert/strict';
import { createRequire } from 'node:module';

const runtimeRequire = createRequire('/opt/dsh/package.json');
const pty = runtimeRequire('node-pty');
const terminal = pty.spawn('/bin/bash', ['-c', 'test -t 1 && printf DSH_DOCKER_TERMINAL_OK'], {
  name: 'xterm-color',
  cols: 80,
  rows: 24,
  cwd: process.env.HOME,
  env: process.env,
});
let output = '';
const result = await new Promise((resolve, reject) => {
  const timeout = setTimeout(() => {
    terminal.kill();
    reject(new Error('The native terminal did not exit within 10 seconds.'));
  }, 10000);
  terminal.onData((data) => { output += data; });
  terminal.onExit((event) => {
    clearTimeout(timeout);
    resolve(event);
  });
});
assert.equal(result.exitCode, 0);
assert.match(output, /DSH_DOCKER_TERMINAL_OK/);
console.log('Native terminal allocation and command execution passed.');
