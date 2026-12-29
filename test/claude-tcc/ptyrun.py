#!/usr/bin/env python3
"""Run a command with a real tty on stdin and print what it wrote.

claude-launch only names and colours a session when `[ -t 0 ]` holds, so the
two paths that were writing version-named TCC rows -- the interactive
`claude -n <name>` and the bare launch that appends `/color <c>` -- cannot be
exercised from a plain pipe at all. script(1) is not an option here either:
it fails on the socket stdin a tool shell hands a test (measured for the
resume harness, 2026-09-07), so this is python's own pty.fork, the same
mechanism test/remote-access/tmux-sessions.py uses.

    python3 ptyrun.py <command> [args...]
"""
import os
import pty
import signal
import sys

# A stub that never exits would hang the suite, and a hung suite in CI reads
# as "still running" rather than as a failure. 60 s is far past the tens of
# milliseconds these launches take.
signal.alarm(60)

pid, fd = pty.fork()
if pid == 0:
    os.execvp(sys.argv[1], sys.argv[1:])

out = b""
while True:
    try:
        chunk = os.read(fd, 65536)
    except OSError:          # the child closed the pty: EIO, not an error here
        break
    if not chunk:
        break
    out += chunk
os.waitpid(pid, 0)
# The tty turns every \n into \r\n; the assertions match plain lines.
sys.stdout.write(out.decode("utf-8", "replace").replace("\r\n", "\n"))
