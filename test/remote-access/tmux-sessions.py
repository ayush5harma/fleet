#!/usr/bin/env python3
"""codex-session / agy-session / claude-session are attach-or-create.

    bash/python3 test/remote-access/tmux-sessions.py

tmux new-session -A needs a terminal, so each run happens inside a pty. The
tmux shim on PATH forces a scratch socket (-L remote-access-test), so nothing touches the
user's own tmux server. The fake agent appends to a marker file, so "the
command ran on create and NOT on attach" is provable by counting lines.
"""
import os
import pty
import shutil
import subprocess
import sys
import tempfile
import time

# The checkout this suite belongs to, taken from the file's own path, so it
# runs from any clone or worktree without being edited.
WT = os.path.dirname(os.path.dirname(os.path.dirname(os.path.abspath(__file__))))
BASE = tempfile.mkdtemp(prefix="remote-access-tmux.")
REAL_TMUX = shutil.which("tmux") or "/run/current-system/sw/bin/tmux"
SOCKET = "remote-access-test"
BIN = os.path.join(BASE, "bin")
DIR_A = os.path.join(BASE, "a")
DIR_B = os.path.join(BASE, "b")
MARK = os.path.join(BASE, "marker")
PATHS_ENV = os.path.join(BASE, "paths.env")

failures = []


def check(label, ok, detail=""):
    print(("PASS  " if ok else "FAIL  ") + label + (("   -- " + detail) if detail else ""))
    if not ok:
        failures.append(label)


def write(path, body, mode=0o755):
    with open(path, "w") as fh:
        fh.write(body)
    os.chmod(path, mode)


def tmux(*args):
    return subprocess.run([REAL_TMUX, "-L", SOCKET, *args],
                          capture_output=True, text=True)


def run_in_pty(argv, env, seconds=3.0):
    """Start argv under a pty, let it settle, then kill it (= detach)."""
    pid, fd = pty.fork()
    if pid == 0:
        os.environ.clear()
        os.environ.update(env)
        try:
            os.execvp(argv[0], argv)
        except Exception:
            os._exit(127)
    deadline = time.time() + seconds
    out = b""
    os.set_blocking(fd, False)
    while time.time() < deadline:
        try:
            chunk = os.read(fd, 65536)
            if chunk:
                out += chunk
        except (BlockingIOError, OSError):
            pass
        time.sleep(0.1)
    try:
        os.kill(pid, 9)
    except ProcessLookupError:
        pass
    os.waitpid(pid, 0)
    os.close(fd)
    return out.decode("utf-8", "replace")


def setup():
    for d in (BIN, DIR_A, DIR_B):
        os.makedirs(d, exist_ok=True)
    # The session scripts gate on SC_CODEX_CLI / SC_ANTIGRAVITY_CLI, which
    # sc_load_paths sources from paths.env AFTER the environment, so an
    # exported value cannot win. Without this file the work Mac's real
    # /etc/system-config/paths.env (SC_CODEX_CLI=0) refused every codex case
    # (14 failures, 2026-10-07). Both CLIs are declared here on purpose: the
    # suite is about the session mechanics, not about which Mac runs it.
    write(PATHS_ENV, "SC_CODEX_CLI=1\nSC_ANTIGRAVITY_CLI=1\n", 0o644)
    write(os.path.join(BIN, "tmux"),
          '#!/bin/sh\nexec %s -L %s "$@"\n' % (REAL_TMUX, SOCKET))
    # The fake agents record that they RAN and in which directory, then hold
    # the pane open so the session survives the detach.
    for name in ("codex", "agy", "claude-launch"):
        write(os.path.join(BIN, name),
              '#!/bin/sh\nprintf "%s ran in %%s\\n" "$PWD" >> %s\nexec sleep 300\n' % (name, MARK))


def marker_lines():
    if not os.path.exists(MARK):
        return []
    with open(MARK) as fh:
        return [ln.strip() for ln in fh if ln.strip()]


def env_for():
    return {
        "PATH": BIN + ":/run/current-system/sw/bin:/usr/bin:/bin:/usr/sbin:/sbin",
        "HOME": os.environ["HOME"],
        "TERM": "xterm-256color",
        "LANG": "en_IN.UTF-8",
        "SC_PATHS_ENV": PATHS_ENV,
        # tmux must not think it is already inside a session.
        "SHELL": "/bin/sh",
    }


def main():
    setup()
    tmux("kill-server")

    print("\n--- codex-session: CREATE in dir A ---")
    out = run_in_pty(["/bin/bash", os.path.join(WT, "scripts/codex-session.sh"), DIR_A], env_for())
    sessions = tmux("list-sessions", "-F", "#{session_name}").stdout.split()
    check("a session named 'codex' exists after the first run", sessions == ["codex"], repr(sessions))
    panes = tmux("list-panes", "-t", "codex", "-F", "#{pane_start_path}").stdout.strip()
    check("it was created in dir A", panes == DIR_A, repr(panes) + " (stdout: " + repr(out[-120:]) + ")")
    lines = marker_lines()
    check("the fake codex ran exactly once on create", len(lines) == 1, repr(lines))
    command = tmux("list-panes", "-t", "codex", "-F", "#{pane_start_command}").stdout.strip()
    check("the durable Codex session enables its managed hooks",
          "--enable hooks" in command, repr(command))

    print("\n--- codex-session: ATTACH, asked for dir B ---")
    run_in_pty(["/bin/bash", os.path.join(WT, "scripts/codex-session.sh"), DIR_B], env_for())
    sessions = tmux("list-sessions", "-F", "#{session_name}").stdout.split()
    check("still exactly one 'codex' session (attached, not a second one)",
          sessions == ["codex"], repr(sessions))
    panes = tmux("list-panes", "-t", "codex", "-F", "#{pane_start_path}").stdout.strip()
    check("it is still dir A -- the -c of the attach run was ignored", panes == DIR_A, repr(panes))
    lines = marker_lines()
    check("the fake codex did NOT run again on attach", len(lines) == 1, repr(lines))

    print("\n--- agy-session: its own session, beside codex ---")
    run_in_pty(["/bin/bash", os.path.join(WT, "scripts/agy-session.sh"), DIR_B], env_for())
    sessions = sorted(tmux("list-sessions", "-F", "#{session_name}").stdout.split())
    check("'agy' and 'codex' are two separate sessions",
          sessions == ["agy", "codex"], repr(sessions))
    lines = marker_lines()
    check("agy ran once, in dir B",
          len(lines) == 2 and lines[1] == "agy ran in " + DIR_B, repr(lines))

    print("\n--- claude-session: its own session name, beside codex ---")
    run_in_pty(["/bin/bash", os.path.join(WT, "scripts/claude-session.sh"), DIR_B], env_for())
    sessions = sorted(tmux("list-sessions", "-F", "#{session_name}").stdout.split())
    check("Claude joins the existing agy and codex sessions",
          sessions == ["agy", "claude", "codex"], repr(sessions))
    lines = marker_lines()
    check("claude-launch ran once, in dir B",
          len(lines) == 3 and lines[2] == "claude-launch ran in " + DIR_B, repr(lines))
    ident = tmux("list-panes", "-t", "claude", "-F", "#{pane_pid}").stdout.strip()
    check("the claude pane is alive", ident.isdigit(), repr(ident))

    print("\n--- claude-session --extended: the other identity, its own session ---")
    run_in_pty(["/bin/bash", os.path.join(WT, "scripts/claude-session.sh"), "--extended", DIR_B], env_for())
    sessions = sorted(tmux("list-sessions", "-F", "#{session_name}").stdout.split())
    check("'claude-extended' is a third session",
          sessions == ["agy", "claude", "claude-extended", "codex"], repr(sessions))

    print("\n--- codex-session with no codex on PATH: refuses, exit 1 ---")
    os.remove(os.path.join(BIN, "codex"))
    env = env_for()
    # "No codex on PATH" has to mean it, and env_for()'s PATH carries the Nix
    # system profile so tmux can be found. A Mac still running a generation
    # built before codex moved off nixpkgs (2026-09-21) has a store
    # /run/current-system/sw/bin/codex, which answered this probe and made the
    # case test nothing -- measured, it reached tmux and failed there instead.
    # The refusal path needs no tool from that profile (it is `command -v`
    # and printf, then exit), so this one case drops it.
    env["PATH"] = BIN + ":/usr/bin:/bin:/usr/sbin:/sbin"
    proc = subprocess.run(["/bin/bash", os.path.join(WT, "scripts/codex-session.sh"), DIR_A],
                          capture_output=True, text=True, env=env)
    check("exit status is 1", proc.returncode == 1, str(proc.returncode))
    # Re-pinned 2026-09-21 to the message the script actually prints. It used
    # to assert "not installed on this fleet", which was right while codex was
    # deliberately absent here; PR #65 re-adopted codex and rewrote this
    # message ("declared for this Mac but not on PATH") without updating the
    # assertion, and this suite was not in that PR's checklist -- so it has
    # been red on main since. The two cases codex-session separates are worth
    # keeping apart, and both are checked: NOT DECLARED (a host that never
    # asked for codex) against DECLARED BUT ABSENT (this one, where the fix is
    # a switch and never a hand install).
    check("it says codex is declared here but not on PATH",
          "declared for this Mac but not on PATH" in proc.stderr, repr(proc.stderr[:200]))
    check("it names the switch, and tools-update as what installs it",
          "nix-switch" in proc.stderr and "tools-update" in proc.stderr,
          repr(proc.stderr[:200]))
    check("it never tells the user to install codex by hand",
          "install it yourself" not in proc.stderr.lower(), repr(proc.stderr[:200]))

    print("\n--- codex-session --remote with no Codex Mac app ---")
    proc = subprocess.run(["/bin/bash", os.path.join(WT, "scripts/codex-session.sh"), "--remote"],
                          capture_output=True, text=True, env=env)
    check("exits 0 and points at SSH or mosh into tmux",
          proc.returncode == 0 and "tmux" in proc.stdout, repr(proc.stdout[:160]))

    tmux("kill-server")
    shutil.rmtree(BASE, ignore_errors=True)
    print("\n%d failure(s)" % len(failures))
    return 1 if failures else 0


if __name__ == "__main__":
    sys.exit(main())
