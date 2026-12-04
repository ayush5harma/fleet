#!/usr/bin/env node
// 2026-09-21: agy 1.2.7 sends server/discover before initialize and waits for
// a reply; mcp-remote@0.1.37 ignores it. A standard method-not-found reply
// lets agy continue the normal MCP handshake without changing the proxy.
const { spawn } = require('node:child_process');

const [command, ...args] = process.argv.slice(2);
if (!command) process.exit(2);
const child = spawn(command, args, { stdio: ['pipe', 'pipe', 'inherit'], detached: true });
let pending = '';
let closed = false;

function forward(line) {
  try {
    const message = JSON.parse(line);
    if (message.method === 'server/discover' && message.id !== undefined) {
      process.stdout.write(JSON.stringify({
        jsonrpc: '2.0', id: message.id,
        error: { code: -32601, message: 'Method not found' },
      }) + '\n');
      return;
    }
  } catch (_) {
    // Forward non-JSON data unchanged; the underlying transport owns it.
  }
  if (!closed) child.stdin.write(line + '\n');
}

process.stdin.setEncoding('utf8');
process.stdin.on('data', chunk => {
  pending += chunk;
  let end;
  while ((end = pending.indexOf('\n')) !== -1) {
    forward(pending.slice(0, end));
    pending = pending.slice(end + 1);
  }
});
process.stdin.on('end', () => {
  if (!closed) {
    if (pending) child.stdin.write(pending);
    child.stdin.end();
  }
});
child.stdout.pipe(process.stdout);
child.stdin.on('error', error => {
  if (error.code !== 'EPIPE') process.exitCode = 1;
});
child.on('error', () => { process.exitCode = 1; });
child.on('close', (code, signal) => {
  closed = true;
  process.stdin.pause();
  process.exitCode = code ?? (signal ? 1 : process.exitCode || 0);
});
for (const signal of ['SIGINT', 'SIGTERM']) {
  process.on(signal, () => {
    if (!closed && child.pid) {
      try { process.kill(-child.pid, signal); } catch (_) { /* Already exited. */ }
    }
  });
}
