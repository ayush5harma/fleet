#!/usr/bin/env python3
"""A new Terminal.app window opens into tmux (hosts/common/home/terminal-tmux.zsh).

    python3 test/terminal/terminal-tmux.py

The hook only acts in an interactive zsh on a tty, so every case runs
`zsh -f -i` inside a pty and types the `source` line, the way ~/.zshrc would
reach it. `-f` keeps this Mac's own rc files out. Two tmux stand-ins on PATH:

  - the real tmux behind a shim that forces a scratch socket and no config, so
    nothing touches the user's own server: which session a window gets, where
    text typed into a new window lands, and what the shell does when tmux
    returns or the window closes;
  - a recording stub, for the cases where tmux must not be called at all and
    for a tmux that fails or returns at once.

What it proves is the promise in the hook's header: a new window never
attaches a session that exists, and every way tmux can end leaves either a
prompt or a closed window, never a dead one.
"""
import os
import pty
import select
import shutil
import signal
import subprocess
import sys
import tempfile
import time

WT = os.path.dirname(os.path.dirname(os.path.dirname(os.path.abspath(__file__))))
HOOK = os.path.join(WT, "hosts/common/home/terminal-tmux.zsh")
ZSH = "/bin/zsh"
REAL_TMUX = shutil.which("tmux") or "/run/current-system/sw/bin/tmux"
BASE = tempfile.mkdtemp(prefix="terminal-tmux.")
# Short, and under BASE (TMUX_TMPDIR below): a socket path has about 100
# characters to live in, and a dead socket left in the user's own tmux
# directory after every run is litter.
SOCKET = "tt-%d" % os.getpid()
REAL_BIN = os.path.join(BASE, "real-bin")
STUB_BIN = os.path.join(BASE, "stub-bin")
EMPTY_BIN = os.path.join(BASE, "empty-bin")
STUB_LOG = os.path.join(BASE, "stub.log")
STUB_RC = os.path.join(BASE, "stub.rc")
STUB_NONEW = os.path.join(BASE, "stub.nonew")
HOME = os.path.join(BASE, "home")
# Split in the typed line so the tty's echo of the command is not the marker.
READY = 'print -r -- "SHELL-""READY"'
# Past the hook's "that was not a session" threshold.
SETTLE = 2.2

failures = []
children = []


class Hung(Exception):
    pass


def on_alarm(signum, frame):
    # Raised, not left to kill the process: the `finally` below is what stops
    # the scratch tmux server and the shells.
    raise Hung("a case did not return within the time limit")


# A case that never returns would hang the suite, and a hung suite reads as
# "still running" rather than as a failure. The whole file takes about 80 s.
signal.signal(signal.SIGALRM, on_alarm)
signal.alarm(240)


def check(label, ok, detail=""):
    print(("  PASS  " if ok else "  FAIL  ") + label + (("   -- " + detail) if detail and not ok else ""))
    if not ok:
        failures.append(label)


def write(path, body, mode=0o755):
    os.makedirs(os.path.dirname(path), exist_ok=True)
    with open(path, "w") as f:
        f.write(body)
    os.chmod(path, mode)


def tmux(*args):
    r = subprocess.run([REAL_TMUX, "-L", SOCKET, "-f", "/dev/null"] + list(args),
                       capture_output=True, text=True, env=dict(os.environ, TMUX_TMPDIR=BASE))
    return r.stdout.strip()


def sessions():
    """{name: attached clients} on the scratch server; {} when it is not up."""
    out = {}
    for line in tmux("list-sessions", "-F", "#{session_name} #{session_attached}").splitlines():
        name, _, n = line.rpartition(" ")
        out[name] = int(n)
    return out


def others():
    return sorted(n for n in sessions() if n != "main")


def wait_for(pred, timeout=10.0):
    # Every window is drained while waiting: a pty nobody reads fills up, and
    # the tmux client drawing into it would block.
    end = time.time() + timeout
    while time.time() < end:
        if pred():
            return True
        for w in children:
            w.pump(0.03)
        time.sleep(0.05)
    return pred()


def settle():
    wait_for(lambda: False, SETTLE)


class Window:
    """One Terminal window: an interactive zsh on a pty with the hook sourced."""

    def __init__(self, bindir, also="", start=True, pre="", under_parent=False, argv=None, **env):
        base = {
            "PATH": bindir + ":/usr/bin:/bin",
            "TMUX_TMPDIR": BASE,
            "HOME": HOME,
            "XDG_CONFIG_HOME": os.path.join(HOME, ".config"),
            "TERM": "xterm-256color",
            "TERM_PROGRAM": "Apple_Terminal",
            # What a pane runs: small, and none of this Mac's rc files.
            "SHELL": "/bin/sh",
        }
        for k, v in env.items():
            if v is None:
                base.pop(k, None)
            else:
                base[k] = v
        self.out = b""
        self.status = None
        self.fd_open = True
        self.pid, self.fd = pty.fork()
        if self.pid == 0:
            os.chdir(HOME)
            if argv:
                os.execve(argv[0], argv, base)
            if under_parent:
                # Terminal's layout: `login` leads the tty's session and the
                # shell is its child, so the hangup goes to the parent.
                os.execve("/bin/sh", ["sh", "-c", "%s%s -f -i; exit $?" % (under_parent, ZSH)], base)
            os.execve(ZSH, ["zsh", "-f", "-i"], base)
        children.append(self)
        # zsh sets its tty up with a flush, which discards anything typed
        # before the first prompt: wait for output, then for it to go quiet.
        end = time.time() + 8.0
        while time.time() < end:
            before = len(self.out)
            self.pump(0.3)
            if self.out and len(self.out) == before:
                break
        if start:
            self.start(also, pre)

    def start(self, also="", pre=""):
        # `pre` stands for what the user's own ~/.zshrc did before the hook.
        # `also` is typed in the same write, before the hook has run: what
        # Terminal does with a .command file or AppleScript's `do script`.
        os.write(self.fd, ("%ssource %s; %s\n%s" % (pre + "\n" if pre else "", HOOK, READY, also)).encode())

    def type(self, line):
        os.write(self.fd, (line + "\n").encode())

    def pump(self, seconds=0.2):
        if self.status is not None or not self.fd_open:
            return
        end = time.time() + seconds
        while time.time() < end:
            r, _, _ = select.select([self.fd], [], [], 0.05)
            if not r:
                continue
            try:
                chunk = os.read(self.fd, 65536)
            except OSError:
                return
            if not chunk:
                return
            self.out += chunk

    def said(self, text, timeout=8.0):
        end = time.time() + timeout
        while time.time() < end:
            self.pump(0.1)
            if text.encode() in self.out:
                return True
        return text.encode() in self.out

    def exited(self, timeout=8.0):
        end = time.time() + timeout
        while time.time() < end:
            self.pump(0.1)
            pid, status = os.waitpid(self.pid, os.WNOHANG)
            if pid:
                self.status = os.waitstatus_to_exitcode(status)
                return True
        return False

    def alive(self):
        if self.status is not None:
            return False
        pid, status = os.waitpid(self.pid, os.WNOHANG)
        if pid:
            self.status = os.waitstatus_to_exitcode(status)
            return False
        return True

    def close_window(self):
        """The window is closed: the pty's other end goes away (a hangup)."""
        if self.fd_open:
            os.close(self.fd)
            self.fd_open = False

    def close(self):
        # The pty goes first: a process that exits with output still queued on
        # a tty nobody reads waits for it to drain, and waitpid with it (the
        # first version of this harness hung here for as long as it was let).
        self.close_window()
        if self.status is None:
            try:
                os.kill(self.pid, 9)
            except OSError:
                pass
            end = time.time() + 5.0
            while time.time() < end:
                try:
                    pid, _ = os.waitpid(self.pid, os.WNOHANG)
                except OSError:
                    break
                if pid:
                    break
                time.sleep(0.05)
            self.status = -9


def stub_calls():
    try:
        with open(STUB_LOG) as f:
            return f.read()
    except OSError:
        return ""


def stub_reset(rc, can_make=True):
    open(STUB_LOG, "w").close()
    with open(STUB_RC, "w") as f:
        f.write(str(rc))
    if can_make:
        if os.path.exists(STUB_NONEW):
            os.remove(STUB_NONEW)
    else:
        open(STUB_NONEW, "w").close()


def own_window(**kw):
    """A window in a session of its own, settled: (window, session name)."""
    had = set(sessions())
    w = Window(REAL_BIN, **kw)
    wait_for(lambda: len(set(sessions()) - had) == 1)
    name = (sorted(set(sessions()) - had) or [""])[0]
    settle()
    return w, name


def client_pid(name):
    return int(tmux("list-clients", "-t", name, "-F", "#{client_pid}").split()[0])


def client_pid_of(w):
    """The tmux client the window's shell started (other clients may be on its session)."""
    return int(subprocess.run(["pgrep", "-P", str(w.pid)], capture_output=True, text=True).stdout.split()[0])


def kill_shell(w):
    """The window's shell is gone, and reaped as `login` or launchd would:
    an unreaped one still answers `kill -0`, which is what the server asks."""
    os.kill(w.pid, signal.SIGKILL)
    # Drained while it is reaped: an exit with output queued on a tty nobody
    # reads waits for the drain. Failing that, the window goes first.
    if not w.exited(3.0):
        w.close_window()
        os.waitpid(w.pid, 0)
        w.status = -9


def session_id(name):
    for line in tmux("list-sessions", "-F", "#{session_name} #{session_id}").splitlines():
        if line.split()[0] == name:
            return line.split()[1]
    return ""


def client_tty(name):
    return tmux("list-clients", "-t", name, "-F", "#{client_name}").split()[0]


def watched(name):
    """The session still carries its window's tty: the server would act on its close."""
    for line in tmux("list-sessions", "-F", "#{session_name} #{@sc-window-tty}").splitlines():
        if line.split()[:1] == [name]:
            return len(line.split()) == 2
    return False


def server_side_cases():
    """The tmux server ends a closed window's session; the window's shell need not.

    A real Terminal window on macOS 27.3 left its session behind when it was
    closed (2026-12-11): the shell's own clean-up runs on a dying terminal.
    So each close here takes the shell out of the picture.
    """
    shim = os.path.join(REAL_BIN, "tmux")

    # First, because it is read last: a shell that outlives its client by the
    # whole thirty seconds the server waits for it.
    f, f_name = own_window()
    os.kill(f.pid, signal.SIGSTOP)
    os.kill(client_pid(f_name), signal.SIGKILL)
    f_at = time.time()
    # And a window that sits through all of the below and is closed last.
    u, u_name = own_window()

    k, k_name = own_window()
    kill_shell(k)
    k.close_window()
    check("a window closed with its shell killed outright: the server ends its session",
          bool(k_name) and wait_for(lambda: k_name not in sessions()), "sessions: %r" % sessions())

    # It is the shell the server waits for: a client that is gone while the
    # shell is still there is not yet a closed window.
    s, s_name = own_window()
    os.kill(s.pid, signal.SIGSTOP)
    os.kill(client_pid(s_name), signal.SIGKILL)
    wait_for(lambda: False, 3.0)
    check("the client gone but the shell still there: the session is left alone meanwhile",
          s_name in sessions(), "sessions: %r" % sessions())
    kill_shell(s)
    check("and it ends once the shell has gone", wait_for(lambda: s_name not in sessions(), 4.0),
          "sessions: %r" % sessions())
    s.close()

    # Somebody arrives between the client going and the shell going: nobody
    # was there at the close, but somebody is now.
    n, n_name = own_window()
    os.kill(n.pid, signal.SIGSTOP)
    os.kill(client_pid(n_name), signal.SIGKILL)
    wait_for(lambda: sessions().get(n_name) == 0)
    late = Window(REAL_BIN, start=False, argv=[shim, "attach-session", "-t", n_name])
    wait_for(lambda: sessions().get(n_name) == 1)
    kill_shell(n)
    n.close()
    wait_for(lambda: False, 2.5)
    check("somebody attached before the shell had gone: the session is theirs",
          sessions().get(n_name) == 1, "sessions: %r" % sessions())
    late.close()

    # Another client on the same session coming and going is not this window.
    w, w_name = own_window()
    v = Window(REAL_BIN, start=False, argv=[shim, "attach-session", "-t", w_name])
    wait_for(lambda: sessions().get(w_name) == 2)
    names = dict(line.split() for line in tmux("list-clients", "-t", w_name, "-F", "#{client_pid} #{client_name}").splitlines())
    tmux("detach-client", "-t", names.get(str(v.pid), ""))
    wait_for(lambda: sessions().get(w_name) == 1)
    wait_for(lambda: False, 1.5)
    check("a second client leaving a window's session changes nothing for the window",
          sessions().get(w_name) == 1 and watched(w_name), "sessions: %r" % sessions())
    v.close()
    kill_shell(w)
    w.close_window()
    check("and closing the window then ends the session", wait_for(lambda: w_name not in sessions()),
          "sessions: %r" % sessions())

    # Somebody else is attached when the window closes: the session is
    # theirs now, whenever they leave. Decided by who was there at the close,
    # as the shell's own attempt decides it, and not by a clock: here they
    # have already left when the shell is found gone.
    h, h_name = own_window()
    o = Window(REAL_BIN, start=False, argv=[shim, "attach-session", "-t", h_name])
    wait_for(lambda: sessions().get(h_name) == 2)
    os.kill(h.pid, signal.SIGSTOP)
    os.kill(client_pid_of(h), signal.SIGKILL)
    wait_for(lambda: sessions().get(h_name) == 1)
    o.close()
    wait_for(lambda: sessions().get(h_name) == 0, 5.0)
    kill_shell(h)
    h.close()
    wait_for(lambda: False, 2.5)
    check("a window closed while somebody else is attached: the session is kept, also after they leave",
          sessions().get(h_name) == 0, "sessions: %r" % sessions())
    check("and it is an ordinary session from then on", not watched(h_name))

    # The window's client was moved to `main` (`tm` does that) before the
    # close: no hook of the window's own session would hear of it leaving.
    x, x_name = own_window()
    x_client = tmux("list-clients", "-t", x_name, "-F", "#{client_name}").split()[0]
    tmux("switch-client", "-c", x_client, "-t", "=main")
    wait_for(lambda: sessions().get(x_name) == 0 and sessions().get("main") == 2)
    kill_shell(x)
    x.close_window()
    check("a window closed after its client moved to `main`: its own session still ends",
          wait_for(lambda: x_name not in sessions()), "sessions: %r" % sessions())
    check("and `main` is where it was", wait_for(lambda: sessions().get("main") == 1), "sessions: %r" % sessions())

    # A detach keeps the session, also when the window is closed a moment
    # later: the shell says "that was a detach" before it can be closed.
    d, d_name = own_window()
    tmux("detach-client", "-s", d_name)
    d.said("SHELL-READY")
    kill_shell(d)
    d.close_window()
    wait_for(lambda: False, 3.0)
    check("a detach, then the window closed at once: the session is kept", d_name in sessions(), "sessions: %r" % sessions())
    # Kept means ordinary: someone attaches from elsewhere and leaves again.
    r = Window(REAL_BIN, start=False, argv=[shim, "attach-session", "-t", d_name])
    wait_for(lambda: sessions().get(d_name) == 1)
    r.close()
    wait_for(lambda: sessions().get(d_name) == 0, 5.0)
    wait_for(lambda: False, 2.5)
    check("a kept session survives a later attach and its end", d_name in sessions(), "sessions: %r" % sessions())

    wait_for(lambda: False, max(0.0, f_at + 33.0 - time.time()))
    check("a shell still there thirty seconds after its client: the session is kept",
          f_name in sessions(), "sessions: %r" % sessions())
    check("and is an ordinary session from then on", wait_for(lambda: not watched(f_name), 3.0))
    kill_shell(f)
    f.close()
    wait_for(lambda: False, 2.5)
    check("so it stays when that shell goes later", f_name in sessions(), "sessions: %r" % sessions())
    # Other windows' clients came and went for half a minute: none of that
    # was this window's, which still takes its session with it.
    check("a window that sat through all of it is still watched", watched(u_name))
    kill_shell(u)
    u.close_window()
    check("and closing it ends its session", wait_for(lambda: u_name not in sessions()), "sessions: %r" % sessions())
    # A tty number comes back to a later window. A session an earlier window
    # left watched under it (its close was never heard of: here that is set
    # up by hand on the kept session `f`, whose shell is long gone) must not
    # be what the later window's close ends.
    z1, z1_name = own_window()
    tty = client_tty(z1_name)
    kill_shell(z1)
    z1.close_window()
    wait_for(lambda: z1_name not in sessions())
    tmux("set-option", "-t", session_id(f_name), "@sc-window-tty", tty)
    z2, z2_name = own_window()
    if client_tty(z2_name) == tty:
        check("a new window on a tty number takes it over from a session left watched under it",
              not watched(f_name))
    else:
        print("  SKIP  the tty number was not handed out again (%s, then %s)" % (tty, client_tty(z2_name)))
    # And should two sessions carry one tty all the same, the newest is the window's.
    tmux("set-option", "-t", session_id(f_name), "@sc-window-tty", client_tty(z2_name))
    kill_shell(z2)
    z2.close_window()
    check("two sessions watched under one tty: the window's own ends",
          wait_for(lambda: z2_name not in sessions()), "sessions: %r" % sessions())
    wait_for(lambda: False, 1.5)
    check("and the other is left alone", f_name in sessions(), "sessions: %r" % sessions())
    for name in (n_name, h_name, d_name, f_name):
        tmux("kill-session", "-t", name)
    check("none of it put a pane into a mode or left a message window",
          set(tmux("list-panes", "-a", "-F", "#{pane_in_mode}").split()) <= {"0"} and sessions() == {"main": 1},
          "sessions: %r" % sessions())


def real_tmux_cases():
    a = Window(REAL_BIN)
    check("the first window makes `main` and lands in it", wait_for(lambda: sessions() == {"main": 1}),
          "sessions: %r" % sessions())

    b = Window(REAL_BIN)
    ok = wait_for(lambda: len(sessions()) == 2 and all(n == 1 for n in sessions().values()))
    check("a second window gets a session of its own, not a mirror of `main`", ok, "sessions: %r" % sessions())
    b_name = (others() or [""])[0]

    settle()
    tmux("detach-client", "-s", b_name)
    check("detaching from a window's own session leaves a prompt", b.said("SHELL-READY") and b.alive())
    check("and the session, with whatever runs in it", sessions().get(b_name) == 0, "sessions: %r" % sessions())
    b.type("source %s; print -r -- \"SECOND-\"\"SOURCE\"" % HOOK)
    check("a second pass in that window stays a shell", b.said("SECOND-SOURCE") and len(sessions()) == 2,
          "sessions: %r" % sessions())
    b.type("exit")
    check("and that shell exits like any other", b.exited())
    tmux("kill-session", "-t", b_name)

    # prefix C-z suspends the client; the session must outlive that.
    s = Window(REAL_BIN)
    wait_for(lambda: len(others()) == 1)
    s_name = (others() or [""])[0]
    settle()
    client = tmux("list-clients", "-t", s_name, "-F", "#{client_name}")
    tmux("suspend-client", "-t", client)
    check("a suspended client (prefix C-z) leaves a prompt", s.said("SHELL-READY") and s.alive())
    check("and its session, with whatever runs in it", s_name in sessions(), "sessions: %r" % sessions())
    s.type("fg")
    check("`fg` returns to it", wait_for(lambda: sessions().get(s_name) == 1), "sessions: %r" % sessions())
    # The hook's function ended with the suspend, so nothing would mark a
    # later detach: the session is the owner's from the suspend on.
    tmux("detach-client", "-s", s_name)
    wait_for(lambda: sessions().get(s_name) == 0)
    kill_shell(s)
    s.close_window()
    wait_for(lambda: False, 2.5)
    check("after a suspend, a detach and the window closed at once keep the session",
          s_name in sessions(), "sessions: %r" % sessions())
    tmux("kill-session", "-t", s_name)

    # Text typed into a new window (a .command file, `do script`) must reach
    # that window's own fresh shell, never a pane that was already running.
    got = os.path.join(BASE, "main-got")
    ran = os.path.join(BASE, "ran-in-new-window")
    tmux("send-keys", "-t", "main", "cat > %s" % got, "Enter")
    c = Window(REAL_BIN, also="touch %s\n" % ran)
    check("text typed into a new window runs in that window's own session", wait_for(lambda: os.path.exists(ran)))
    time.sleep(0.5)
    tmux("send-keys", "-t", "main", "C-d")
    wait_for(lambda: os.path.exists(got), 3.0)
    leaked = open(got).read() if os.path.exists(got) else ""
    check("and nothing of it reaches what was running in `main`", leaked == "", repr(leaked))
    c_name = (others() or [""])[0]

    settle()
    c.close_window()
    check("closing a window ends that window's own session", wait_for(lambda: c_name not in sessions()),
          "sessions: %r" % sessions())
    check("and its shell", c.exited())
    check("`main` is untouched", sessions() == {"main": 1}, "sessions: %r" % sessions())

    d = Window(REAL_BIN)
    wait_for(lambda: len(sessions()) == 2)
    d_name = (others() or [""])[0]
    settle()
    tmux("kill-session", "-t", d_name)
    check("a session that ends closes its window's shell", d.exited() and d.status == 0, "status %r" % d.status)
    check("with no prompt in between", b"SHELL-READY" not in d.out)

    # The same, in the layout a real Terminal window has: the shell is not
    # the tty's session leader, so only the tmux client hears the hangup.
    # Both kinds of parent: one that dies of the hangup (the shell then gets
    # one of its own, late) and one that ignores it (the shell gets none).
    for kind, prefix in (("dies of the hangup", ": ; "), ("ignores the hangup", "trap '' HUP; ")):
        had = set(sessions())
        f = Window(REAL_BIN, under_parent=prefix)
        wait_for(lambda: len(set(sessions()) - had) == 1)
        f_name = (sorted(set(sessions()) - had) or [""])[0]
        settle()
        f.close_window()
        check("closing a window whose shell runs under a parent that %s ends its session too" % kind,
              bool(f_name) and wait_for(lambda: f_name not in sessions()), "sessions: %r" % sessions())
        check("`main` is still untouched", sessions().get("main") == 1, "sessions: %r" % sessions())
        if f_name in sessions():
            tmux("kill-session", "-t", f_name)

    server_side_cases()

    a.close_window()
    check("closing the window on `main` leaves `main` running", a.exited() and wait_for(lambda: sessions() == {"main": 0}),
          "sessions: %r" % sessions())

    e = Window(REAL_BIN)
    ok = wait_for(lambda: len(sessions()) == 2 and sessions().get("main") == 0)
    check("a later window does not attach the waiting `main` (that is `tm`)", ok, "sessions: %r" % sessions())
    e.close()
    tmux("kill-server")

    # A login that restores several windows: they start at the same moment.
    trio = [Window(REAL_BIN, start=False) for _ in range(3)]
    for w in trio:
        w.start()
    ok = wait_for(lambda: len(sessions()) == 3 and all(n == 1 for n in sessions().values()))
    check("three windows at once: one makes `main`, none mirrors another", ok, "sessions: %r" % sessions())
    for w in trio:
        w.close()
    tmux("kill-server")

    # `tm` typed in a pane of a window's own session: the alias as shell.nix
    # declares it, in zsh, where an unquoted `=main` is a command lookup.
    import re
    nix = open(os.path.join(WT, "hosts/common/home/shell.nix")).read()
    m = re.search(r'^\s*tm = "(.*)";$', nix, re.M)
    body = m.group(1).replace('\\"', '"') if m else ""
    check("the `tm` alias was found in shell.nix", bool(body))
    shim = os.path.join(REAL_BIN, "tmux")
    g = Window(REAL_BIN, start=False, argv=[shim, "new-session", "-s", "other", "%s -f -i" % ZSH])
    wait_for(lambda: sessions() == {"other": 1})
    tmux("send-keys", "-t", "other", "-l", body)
    tmux("send-keys", "-t", "other", "Enter")
    check("`tm` inside tmux makes `main` and moves this client to it",
          wait_for(lambda: sessions() == {"main": 1, "other": 0}), "sessions: %r" % sessions())
    tmux("send-keys", "-t", "main", "-l", body)
    tmux("send-keys", "-t", "main", "Enter")
    time.sleep(1.0)
    check("and typed again in `main` it changes nothing", sessions() == {"main": 1, "other": 0}, "sessions: %r" % sessions())
    g.close()
    tmux("kill-server")


def main():
    os.makedirs(HOME)
    os.makedirs(EMPTY_BIN)
    write(os.path.join(REAL_BIN, "tmux"),
          '#!/bin/sh\nexec "%s" -L "%s" -f /dev/null "$@"\n' % (REAL_TMUX, SOCKET))
    # new-session answers a session id unless told it cannot make one;
    # attach-session exits with the status under test; nothing else succeeds.
    write(os.path.join(STUB_BIN, "tmux"),
          '#!/bin/sh\nprintf \'%%s\\n\' "$*" >> "%s"\n'
          'case "$1" in\n'
          '  new-session) [ -e "%s" ] && exit 1; printf \'$7\\n\'; exit 0 ;;\n'
          '  attach-session) exit "$(cat "%s")" ;;\n'
          '  *) exit 1 ;;\n'
          'esac\n' % (STUB_LOG, STUB_NONEW, STUB_RC))

    print("================ 5. a new window opens into tmux =========================")
    if not os.access(REAL_TMUX, os.X_OK):
        print("  SKIP  tmux is not installed")
    else:
        real_tmux_cases()

    print("================ 6. a tmux that fails leaves a prompt ====================")
    stub_reset(1)
    w = Window(STUB_BIN)
    check("attach fails: this is a plain shell", w.said("SHELL-READY") and w.alive())
    check("and one line says so", b"tmux did not start (status 1)" in w.out)
    calls = stub_calls()
    check("it made `main` detached, then attached what it made",
          "new-session -d -s main" in calls and "attach-session -t $7" in calls, calls)
    check("and never asked to attach-or-create", " -A" not in calls, calls)
    w.close()

    stub_reset(0, can_make=False)
    w = Window(STUB_BIN)
    check("no session can be made: a plain shell, and it says so",
          w.said("SHELL-READY") and w.alive() and b"tmux could not make a session" in w.out)
    check("nothing was attached", "attach-session" not in stub_calls(), stub_calls())
    w.close()

    stub_reset(0)
    w = Window(STUB_BIN)
    check("zero, but back at once: still a plain shell, the window stays", w.said("SHELL-READY") and w.alive())
    w.close()

    # The hook runs last in the user's own ~/.zshrc, under its options and
    # aliases. Each of these broke an earlier version of it.
    stub_reset(1)
    w = Window(STUB_BIN, pre="setopt err_exit ksh_arrays no_unset; alias tmux=false")
    check("ERR_EXIT, KSH_ARRAYS, NO_UNSET and an alias named tmux: still a plain shell after a failed attach",
          w.said("SHELL-READY") and w.alive() and b"tmux did not start (status 1)" in w.out)
    check("and it was the real tmux that was asked", "new-session -d -s main" in stub_calls(), stub_calls())
    w.close()

    print("================ 7. where the hook does nothing ==========================")
    marker = os.path.join(HOME, ".config/system-config/no-terminal-tmux")
    cases = [
        ("another terminal app", STUB_BIN, {"TERM_PROGRAM": "vscode"}),
        ("no TERM_PROGRAM at all", STUB_BIN, {"TERM_PROGRAM": None}),
        ("already inside tmux", STUB_BIN, {"TMUX": "/tmp/x,1,0"}),
        ("an ssh login", STUB_BIN, {"SSH_CONNECTION": "192.0.2.1 1 192.0.2.2 22"}),
        ("a shell under a window that had its tmux", STUB_BIN, {"SC_TERMINAL_TMUX_SEEN": "1"}),
        ("no tmux on PATH", EMPTY_BIN, {}),
    ]
    for label, bindir, env in cases:
        stub_reset(0)
        w = Window(bindir, **env)
        check("%s: a plain shell, tmux never called" % label,
              w.said("SHELL-READY") and w.alive() and stub_calls() == "", stub_calls())
        w.close()

    write(marker, "", 0o644)
    stub_reset(0)
    w = Window(STUB_BIN)
    check("the opt-out file: a plain shell, tmux never called",
          w.said("SHELL-READY") and w.alive() and stub_calls() == "", stub_calls())
    w.close()
    os.remove(marker)

    stub_reset(0)
    env = {"PATH": STUB_BIN + ":/usr/bin:/bin", "HOME": HOME, "TERM": "xterm-256color",
           "TERM_PROGRAM": "Apple_Terminal"}
    r = subprocess.run([ZSH, "-f", "-i", "-c", "source %s; %s" % (HOOK, READY)],
                       env=env, stdin=subprocess.DEVNULL, capture_output=True, text=True)
    check("no tty (a script's `zsh -i -c`): tmux never called",
          "SHELL-READY" in r.stdout and stub_calls() == "", stub_calls())


try:
    main()
except Hung as e:
    check(str(e), False)
finally:
    signal.alarm(0)
    for w in children:
        w.close()
    subprocess.run([REAL_TMUX, "-L", SOCKET, "kill-server"], capture_output=True,
                   env=dict(os.environ, TMUX_TMPDIR=BASE))
    shutil.rmtree(BASE, ignore_errors=True)

print("\n%d failed" % len(failures))
sys.exit(1 if failures else 0)
