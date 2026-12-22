#!/usr/bin/env python3
"""Terminal windows get their tmux panes back (scripts/tmux-snapshot.sh and the
restore step of hosts/common/home/terminal-tmux.zsh).

    python3 test/terminal/tmux-snapshot.py

Offline, on a private tmux server: its socket is under a scratch TMUX_TMPDIR,
`tmux` on PATH is a shim that forces that socket with no config, TMUX is
dropped from the environment, and HOME, XDG_STATE_HOME and XDG_CONFIG_HOME are
scratch directories. Nothing here can reach a session of the person running it.

A restart is stood in for by `kill-server`. A real Terminal restart, and that
Terminal hands a restored window its TERM_SESSION_ID again, are not tested.
"""
import glob
import json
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
SCRIPT = os.path.join(WT, "scripts/tmux-snapshot.sh")
ZSH = "/bin/zsh"
REAL_TMUX = shutil.which("tmux") or "/run/current-system/sw/bin/tmux"
BASE = os.path.realpath(tempfile.mkdtemp(prefix="tsnap."))
SOCKET = "ts-%d" % os.getpid()
BIN = os.path.join(BASE, "bin")
HOME = os.path.join(BASE, "home")
STATE = os.path.join(BASE, "state")
ROOT = os.path.join(STATE, "system-config/tmux-windows")
CONFIG = os.path.join(HOME, ".config")
OPTOUT = os.path.join(CONFIG, "system-config/no-tmux-restore")
ID = "0F1E2D3C-1111-4222-8333-ABCDEF012345"
NONE = 4  # restore's status for "there was nothing to restore"
UUID = "1a2b3c4d-5e6f-4a1b-8c2d-0123456789ab"

os.environ.pop("TMUX", None)
os.environ.pop("TMUX_PANE", None)
ENV = {
    "PATH": BIN + ":/usr/bin:/bin",
    "HOME": HOME,
    "TMUX_TMPDIR": BASE,
    "XDG_STATE_HOME": STATE,
    "XDG_CONFIG_HOME": CONFIG,
    "SHELL": "/bin/sh",
    "TERM": "xterm-256color",
}

failures = []
children = []


class Hung(Exception):
    pass


def on_alarm(signum, frame):
    raise Hung("a case did not return within the time limit")


signal.signal(signal.SIGALRM, on_alarm)
signal.alarm(240)


def check(label, ok, detail=""):
    print(("  PASS  " if ok else "  FAIL  ") + label + (("   -- " + str(detail)) if detail and not ok else ""))
    if not ok:
        failures.append(label)


def write(path, body, mode=0o644):
    os.makedirs(os.path.dirname(path), exist_ok=True)
    with open(path, "w") as f:
        f.write(body)
    os.chmod(path, mode)


def read(path):
    try:
        with open(path, errors="replace") as f:
            return f.read()
    except OSError:
        return ""


def tmux(*args):
    r = subprocess.run([os.path.join(BIN, "tmux"), "-u"] + list(args), capture_output=True, text=True, env=ENV)
    return r.stdout.rstrip("\n")


def kill_server():
    tmux("kill-server")
    wait_for(lambda: subprocess.run([os.path.join(BIN, "tmux"), "ls"], capture_output=True, env=ENV).returncode != 0, 5.0)


def sessions():
    """{session id: (name, @sc-term-id)}; {} when the server is not up."""
    out = {}
    for line in tmux("list-sessions", "-F", "#{session_id}\t#{session_name}\t#{@sc-term-id}").splitlines():
        sid, name, key = line.split("\t")
        out[sid] = (name, key)
    return out


def snap(*args, bash="/bin/bash", **env):
    """Run the script, by default under macOS's own bash 3.2."""
    e = dict(ENV, **env)
    r = subprocess.run([bash, os.path.join(BIN, "tmux-snapshot")] + list(args),
                       capture_output=True, text=True, env=e, timeout=30)
    return r.returncode, r.stdout, r.stderr


def wait_for(pred, timeout=10.0):
    end = time.time() + timeout
    while time.time() < end:
        for w in children:
            w.pump(0.02)
        if pred():
            return True
        time.sleep(0.05)
    return pred()


def pane_ids(target):
    return tmux("list-panes", "-s", "-t", target, "-F", "#{pane_id}").split()


def show(pane):
    return tmux("capture-pane", "-p", "-J", "-S", "-", "-t", pane)


def say(pane, line, expect):
    tmux("send-keys", "-t", pane, "-l", line)
    tmux("send-keys", "-t", pane, "Enter")
    return wait_for(lambda: expect in show(pane).split("\n") or any(l.endswith(expect) for l in show(pane).split("\n")))


def per_window(sid):
    return [tmux("list-panes", "-t", w, "-F", "#{pane_id}").count("%") for w in
            tmux("list-windows", "-t", sid, "-F", "#{window_id}").split()]


def shape(sid):
    """What a restore has to give back, in one comparable value."""
    windows = []
    for line in tmux("list-windows", "-t", sid, "-F",
                     "#{window_index}\t#{window_name}\t#{window_active}\t#{window_zoomed_flag}\t#{automatic-rename}\t#{window_id}").splitlines():
        idx, name, active, zoomed, auto, wid = line.split("\t")
        panes = []
        for p in tmux("list-panes", "-t", wid, "-F",
                      "#{pane_index}\t#{pane_active}\t#{pane_width}x#{pane_height}+#{pane_left}+#{pane_top}\t#{pane_current_path}").splitlines():
            panes.append(tuple(p.split("\t")))
        windows.append((idx, name if auto == "0" else "(automatic)", active, zoomed, auto, tuple(panes)))
    return windows


def marks(sid):
    """For each pane in order, the MARK- lines it shows."""
    return [[l for l in show(p).split("\n") if l.startswith("MARK-")] for p in pane_ids(sid)]


def tree(path):
    out = {}
    for d, _, files in os.walk(path):
        for f in files:
            out[os.path.relpath(os.path.join(d, f), path)] = read(os.path.join(d, f))
    return out


DIRS = ["plain", "with space", "hash #H ##x #{session_id}", "percent %H", "semi;", "café"]


def build(key=ID, name="main"):
    """A session with two split windows, one of them zoomed, and a gap in the
    window numbers; every pane in a directory of its own with a line of its own."""
    dirs = [os.path.join(BASE, "work", d) for d in DIRS]
    for d in dirs:
        os.makedirs(d, exist_ok=True)
    args = ["new-session", "-d", "-x", "150", "-y", "40", "-P", "-F", "#{session_id}"]
    if name:
        args += ["-s", name]
    sid = tmux(*args)
    first = pane_ids(sid)[0]
    w1 = tmux("display-message", "-p", "-t", first, "#{window_id}")
    b = tmux("split-window", "-d", "-h", "-l", "50", "-t", first, "-P", "-F", "#{pane_id}")
    c = tmux("split-window", "-d", "-v", "-l", "8", "-t", first, "-P", "-F", "#{pane_id}")
    d = tmux("split-window", "-d", "-v", "-l", "25", "-t", b, "-P", "-F", "#{pane_id}")
    tmux("rename-window", "-t", w1, "edit ##1")
    w2 = tmux("new-window", "-d", "-t", sid + ":5", "-P", "-F", "#{window_id}")
    e = tmux("list-panes", "-t", w2, "-F", "#{pane_id}")
    f = tmux("split-window", "-d", "-v", "-t", e, "-P", "-F", "#{pane_id}")
    order = pane_ids(sid)
    for n, (pane, path) in enumerate(zip(order, dirs)):
        # As escapes: the pane's sh has no locale and drops non-ASCII typing.
        quoted = "$'" + "".join(chr(b) if 32 <= b < 127 and chr(b) not in "'\\" else "\\x%02x" % b
                               for b in path.encode()) + "'"
        say(pane, "cd %s && printf 'MARK-''%d\\n'" % (quoted, n), "MARK-%d" % n)
    tmux("select-pane", "-t", order[2])
    tmux("select-pane", "-t", f)
    tmux("resize-pane", "-Z", "-t", f)
    tmux("select-window", "-t", w2)
    if key is not None:
        tmux("set-option", "-t", sid, "@sc-term-id", key)
    # A fixture that did not take is a test of less than it says.
    if not (wait_for(lambda: [p[3] for w in shape(sid) for p in w[5]] == dirs, 5.0)
            and marks(sid) == [["MARK-%d" % n] for n in range(len(dirs))]):
        check("the fixture: every pane in its directory with its line", False, (shape(sid), marks(sid)))
    return sid


# The fields of a record in <id>/panes, as tmux-snapshot.sh writes them.
NAME, WINDOW, WIDTH, LAYOUT, TTY, PATH = 1, 2, 5, 7, 14, 15


def edit(key, field, value, window=None):
    """Rewrites one field of a saved snapshot's records."""
    path = os.path.join(ROOT, key, "panes")
    rows = [line.split("\t") for line in read(path).rstrip("\n").split("\n")]
    for row in rows:
        if window is None or row[WINDOW] == window:
            row[field] = value
    write(path, "".join("\t".join(r) + "\n" for r in rows))


def saved(key, n=1):
    """The saved text of pane n of the first window (both count from 1 here)."""
    return read(os.path.join(ROOT, key, "1.%d" % n))


def clone(key, new):
    shutil.rmtree(os.path.join(ROOT, new), ignore_errors=True)
    shutil.copytree(os.path.join(ROOT, key), os.path.join(ROOT, new))


def wrapper(name, body):
    """A TMUX_BIN that stands between the script and the private server."""
    path = os.path.join(BASE, name)
    write(path, "#!/bin/bash\nreal='%s'\n%s\n" % (os.path.join(BIN, "tmux"), body), 0o755)
    return path


def restored_line(out):
    parts = out.split()
    if out.count("\n") == 1 and len(parts) == 2 and parts[0].startswith("$") and parts[1] in ("main", "own"):
        return parts[0], parts[1]
    return None, None


def round_trip():
    print("================ save, restart, restore ===================================")
    sid = build()
    other = tmux("new-session", "-d", "-s", "untagged", "-P", "-F", "#{session_id}")
    before, texts = shape(sid), marks(sid)
    check("the fixture: four panes in one window, two in the other", per_window(sid) == [4, 2], per_window(sid))
    rc, out, err = snap("save")
    check("save succeeds and is silent", rc == 0 and out == "" and err == "", (rc, out, err))
    check("only the tagged session is written", sorted(os.listdir(ROOT)) == ["+lock", "+ran", ID], os.listdir(ROOT))
    modes = {oct(os.stat(ROOT).st_mode & 0o777)}
    fmodes = set()
    for d, _, files in os.walk(os.path.join(ROOT, ID)):
        modes.add(oct(os.stat(d).st_mode & 0o777))
        fmodes.update(oct(os.stat(os.path.join(d, f)).st_mode & 0o777) for f in files)
    check("directories are 0700 and files 0600", modes == {"0o700"} and fmodes == {"0o600"}, (modes, fmodes))
    tmux("kill-session", "-t", other)
    kill_server()

    rc, out, err = snap("restore", ID)
    new, kind = restored_line(out)
    check("restore prints the session id and `main`", rc == 0 and kind == "main", (rc, out, err))
    if not new:
        return
    check("the session is called main and tagged with the id", sessions() == {new: ("main", ID)}, sessions())
    wait_for(lambda: shape(new) == before, 8.0)
    after = shape(new)
    check("the same windows, by number, name, active and zoom flag",
          [w[:5] for w in after] == [w[:5] for w in before], ([w[:5] for w in before], [w[:5] for w in after]))
    check("the same panes: order, active pane and geometry",
          [[p[:3] for p in w[5]] for w in after] == [[p[:3] for p in w[5]] for w in before],
          ([w[5] for w in before], [w[5] for w in after]))
    check("the same directories, with spaces, #, %, ; and non-ASCII in them",
          [p[3] for w in after for p in w[5]] == [p[3] for w in before for p in w[5]],
          [p[3] for w in after for p in w[5]])
    check("each pane shows its own saved text", wait_for(lambda: marks(new) == texts) and len(texts) == 6,
          (texts, marks(new)))
    check("and the line that says when it was taken", all("-- snapshot of 2" in show(p) for p in pane_ids(new)))
    check("an idle shell leaves no `was running`", not any("was running" in show(p) for p in pane_ids(new)))
    pane = pane_ids(new)[0]
    check("a restored pane ends in a shell", say(pane, "echo ALIVE-$((40+2))", "ALIVE-42"), show(pane))
    pid = tmux("display-message", "-p", "-t", pane, "#{pane_pid}")
    cmd = subprocess.run(["ps", "-o", "command=", "-p", pid], capture_output=True, text=True).stdout.strip()
    check("which is a login shell, as any pane's is", cmd.startswith("-"), cmd)
    check("the saved size is not left as the session's default", tmux("show-options", "-t", new, "default-size") == "",
          tmux("show-options", "-t", new, "default-size"))
    rc, out, err = snap("save")
    check("the restored session is saved again, with its text",
          rc == 0 and "MARK-0" in saved(ID), tree(os.path.join(ROOT, ID)).keys())
    kill_server()

    newer = "/run/current-system/sw/bin/bash"
    if os.access(newer, os.X_OK):
        rc, out, err = snap("restore", ID, bash=newer)
        check("restore under a newer bash too", restored_line(out)[1] == "main", (rc, out, err))
        rc, out, err = snap("save", bash=newer)
        check("and save", rc == 0 and err == "", (rc, err))
        kill_server()


def stamps(key):
    """When each file of a snapshot was written: what a save that skips leaves."""
    root = os.path.join(ROOT, key)
    return {f: os.stat(os.path.join(root, f)).st_mtime_ns for f in sorted(os.listdir(root))}


def unchanged():
    print("================ an idle session is not written again =====================")
    sid = tmux("new-session", "-d", "-P", "-F", "#{session_id}")
    tmux("set-option", "-t", sid, "@sc-term-id", ID)
    pane = pane_ids(sid)[0]
    say(pane, "printf 'MARK-''ONE\\n'", "MARK-ONE")
    time.sleep(1.2)   # past the second of the last output
    snap("save")
    first = stamps(ID)
    then = time.time() - 13 * 86400
    os.utime(os.path.join(ROOT, ID), (then, then))
    snap("save")
    check("nothing happened: no file is written", stamps(ID) == first, (first, stamps(ID)))
    check("and the folder is touched, so that it is not pruned", time.time() - os.stat(os.path.join(ROOT, ID)).st_mtime < 60)
    say(pane, "printf 'MARK-''TWO\\n'", "MARK-TWO")
    time.sleep(1.2)
    snap("save")
    check("output: written again", "MARK-TWO" in saved(ID) and stamps(ID) != first, saved(ID))
    second = stamps(ID)
    tmux("rename-window", "-t", sid, "renamed")
    snap("save")
    check("a change that prints nothing, a window's name: written again", stamps(ID) != second)
    # Output in the very second the records are read may be followed by more in
    # that second, which the stamp cannot tell apart.
    body = ('case " $* " in *" list-panes "*"window_activity"*) "$real" "$@" | awk -F"\\t" -v OFS="\\t" -v at="$AT" '
            '\'{ $1 = at == "now" ? systime() : at } 1\'; exit ;; esac\nexec "$real" "$@"')
    body = body.replace("systime()", '"\'"$(date +%s)"\'"')
    stamp = wrapper("tmux-stamp", body)
    for at, kept in (("now", "0"), ("1", "1")):
        shutil.rmtree(os.path.join(ROOT, ID))
        snap("save", TMUX_BIN=stamp, AT=at)
        got = read(os.path.join(ROOT, ID, "panes")).split("\t")[0]
        check("activity %s is stored as %s" % ("in the second of the save" if at == "now" else "long past",
                                              "unseen" if kept == "0" else "it is"), got == kept, got)
    kill_server()


def locked():
    print("================ one save at a time, and a save that was killed ===========")
    sid = tmux("new-session", "-d", "-P", "-F", "#{session_id}")
    tmux("set-option", "-t", sid, "@sc-term-id", ID)
    say(pane_ids(sid)[0], "printf 'MARK-''ONE\\n'", "MARK-ONE")
    os.makedirs(ROOT, exist_ok=True)
    lock = os.path.join(ROOT, "+lock")
    holder = subprocess.Popen(["/usr/bin/lockf", "-k", "-t", "0", lock, "sleep", "20"], start_new_session=True)
    time.sleep(0.5)
    rc, out, err = snap("save")
    check("while another holds the lock: nothing written, nothing said, success",
          rc == 0 and err == "" and not os.path.exists(os.path.join(ROOT, ID)), (rc, err, os.listdir(ROOT)))
    os.killpg(holder.pid, signal.SIGKILL)
    holder.wait()
    rc, out, err = snap("save")
    check("a holder that was killed keeps nothing", rc == 0 and "MARK-ONE" in saved(ID), (rc, err, os.listdir(ROOT)))

    # Killed between the two renames: the only good copy is the one set aside.
    os.rename(os.path.join(ROOT, ID), os.path.join(ROOT, "+old." + ID))
    kill_server()
    rc, out, err = snap("restore", ID)
    new = restored_line(out)[0]
    check("restore falls back to the copy set aside", new is not None and wait_for(lambda: marks(new) == [["MARK-ONE"]]),
          (rc, out, err, os.listdir(ROOT)))
    time.sleep(1.2)
    snap("save")
    check("and the next save leaves one snapshot, in its place",
          sorted(os.listdir(ROOT)) == sorted(["+lock", "+ran", ID]), os.listdir(ROOT))

    # A failure that stays: the agent's log gets it once an hour.
    fails = wrapper("tmux-nocapture", 'for a; do [ "$a" = capture-pane ] && exit 1; done\nexec "$real" "$@"')
    said = []
    for n in range(3):
        say(pane_ids(new)[0], "printf 'MARK-''%d\\n'" % n, "MARK-%d" % n)
        said.append(snap("save", TMUX_BIN=fails)[2])
    check("a save that keeps failing says so once", "could not read session" in said[0] and said[1:] == ["", ""], said)
    stamp = ROOT + ".said"
    then = time.time() - 61 * 60
    os.utime(stamp, (then, then))
    check("and again after an hour", "could not read session" in snap("save", TMUX_BIN=fails)[2])
    kill_server()


def default_command():
    print("================ a restored pane ends where a new one would ================")
    kill_server()
    conf = os.path.join(BASE, "tmux.conf")
    plain = read(conf)
    for label, line, expect in (("with a default-command: in it", "set -g default-command 'exec env SC_DC=yes /bin/sh'\n", "DC-yes."),
                                ("control: without one: a shell", "", "DC-.")):
        write(conf, plain + line)
        rc, out, err = snap("restore", ID)
        new = restored_line(out)[0]
        check(label, new is not None and say(pane_ids(new)[0], "echo DC-$SC_DC.", expect), (out, err, new and show(pane_ids(new)[0])))
        kill_server()
    write(conf, plain)


def odd_paths():
    print("================ a tab or a newline in a directory ========================")
    tabbed, broken = os.path.join(BASE, "work", "ta\tb"), os.path.join(BASE, "work", "new\nline")
    for d in (tabbed, broken):
        os.makedirs(d, exist_ok=True)
    sid = tmux("new-session", "-d", "-P", "-F", "#{session_id}", "-c", tabbed)
    tmux("split-window", "-d", "-t", sid, "-c", broken)
    tmux("split-window", "-d", "-t", sid, "-c", BASE)
    tmux("set-option", "-t", sid, "@sc-term-id", "ODD")

    def cwds(s):
        return [tmux("display-message", "-p", "-t", p, "#{pane_current_path}") for p in pane_ids(s)]

    wait_for(lambda: sorted(cwds(sid)) == sorted([tabbed, broken, BASE]))
    before = cwds(sid)
    snap("save")
    kill_server()
    rc, out, err = snap("restore", "ODD")
    new = restored_line(out)[0]
    got = cwds(new) if new else []
    check("the tab comes back, the newline falls back to home, the others are unharmed",
          got == [HOME if d == broken else d for d in before] and len(got) == 3, (got, err))
    kill_server()


def refusals():
    print("================ when restore must not, or cannot ==========================")
    # `main` exists: the snapshot of a `main` comes back beside it, and still as
    # a `main`, one that no window's close may end.
    keep = tmux("new-session", "-d", "-s", "main", "-P", "-F", "#{session_id}")
    rc, out, err = snap("restore", ID)
    new, kind = restored_line(out)
    check("with a `main` already there: restored beside it as `main` all the same, and it left alone",
          kind == "main" and sessions()[new][0] != "main" and sessions().get(keep) == ("main", "")
          and len(pane_ids(keep)) == 1, (out, err, sessions()))
    had = sessions()
    rc, out, err = snap("restore", ID)
    check("a live session with the same id: no restore, nothing printed, and not the `nothing to restore` status",
          rc not in (0, NONE) and out == "" and sessions() == had, (rc, out, sessions()))
    rc, out, err = snap("restore", "NOT-SAVED-YET")
    check("control: an id nothing carries and nothing saved: `nothing to restore`", rc == NONE and out == "", (rc, out))
    tmux("set-option", "-t", keep, "@sc-term-id", "NOT-SAVED-YET")
    rc, out, err = snap("restore", "NOT-SAVED-YET")
    check("an id a live session carries with nothing saved yet: not that status either", rc not in (0, NONE), rc)
    tmux("set-option", "-u", "-t", keep, "@sc-term-id")
    tmux("set-option", "-t", new, "@sc-term-id", "SOMEBODY-ELSE")
    rc, out, err = snap("restore", ID)
    check("control: the same live session under another id does not stop it", restored_line(out)[0] is not None, (rc, out, err))
    kill_server()

    for label, bad in (("empty", ""), ("a dot", "."), ("two dots", ".."), ("a slash", "a/b"),
                       ("a space", "a b"), ("81 characters", "x" * 81), ("a newline", "a\nb")):
        rc, out, err = snap("restore", bad)
        check("an id with %s is refused and starts no server" % label,
              rc != 0 and out == "" and tmux("ls") == "", (rc, out, sessions()))
    # A session its owner named comes back under that name, when it is free.
    sid = tmux("new-session", "-d", "-P", "-F", "#{session_id}")
    tmux("set-option", "-t", sid, "@sc-term-id", "NAMED")
    tmux("rename-session", "-t", sid, "work ##H ##{host}")
    snap("save")
    name = sessions()[sid][0]
    check("the fixture: the name holds what tmux would expand", name == "work #H #{host}", name)
    kill_server()
    rc, out, err = snap("restore", "NAMED")
    new, kind = restored_line(out)
    check("a renamed session comes back under its name, as the window's own",
          kind == "own" and sessions()[new][0] == name, (out, err, sessions()))
    tmux("set-option", "-t", new, "@sc-term-id", "SOMEBODY-ELSE")
    rc, out, err = snap("restore", "NAMED")
    other = restored_line(out)[0]
    check("with the name taken: under another", other is not None and sessions()[other][0] != name, sessions())
    kill_server()
    sid = tmux("new-session", "-d", "-P", "-F", "#{session_id}")
    tmux("set-option", "-t", sid, "@sc-term-id", "NUMBERED")
    snap("save")
    number = sessions()[sid][0]
    kill_server()
    tmux("new-session", "-d")
    tmux("new-session", "-d")
    tmux("kill-session", "-t", "=" + number)
    rc, out, err = snap("restore", "NUMBERED")
    new = restored_line(out)[0]
    check("a number tmux gave is not asked for again", new is not None and sessions()[new][0] != number,
          (number, sessions()))
    kill_server()

    clone(ID, "x" * 80)
    rc, out, err = snap("restore", "x" * 80)
    check("control: 80 characters are accepted", restored_line(out)[1] == "main", (rc, out, err))
    kill_server()

    rc, out, err = snap("restore", "NO-SNAPSHOT")
    check("no snapshot: silent, and no server started", rc == NONE and out == "" and err == "" and tmux("ls") == "",
          (rc, out, err))
    write(OPTOUT, "")
    rc, out, err = snap("restore", ID)
    check("the opt-out file stops a restore run by hand, and says the snapshot was not had",
          rc not in (0, NONE) and out == "" and tmux("ls") == "", (rc, out))
    os.remove(OPTOUT)

    bystander = tmux("new-session", "-d", "-s", "bystander", "-P", "-F", "#{session_id}")
    had = sessions()
    # Only what cannot be created ends a restore. The rest is dressing: the
    # panes and their text are there without it.
    for label, key, damage, body in (
        ("a layout tmux cannot read", "BAD-LAYOUT", '{"V":2,"L":{', None),
        ("a layout with room for fewer panes", "SMALL-LAYOUT",
         '{"V":2,"L":{"t":"p","w":150,"h":40,"x":0,"y":0,"i":0}}', None),
        ("a saved layout that is refused", "NO-LAYOUT", None,
         'case "$*" in *select-layout*"{"*) exit 1 ;; esac'),
        ("names, active pane, zoom and default size all failing", "NO-DRESSING", None,
         'case " $* " in *" rename-window "*|*" select-pane "*|*" resize-pane "*|*" select-window "*) exit 1 ;;\n'
         '  *" set-option -u "*) exit 1 ;; esac'),
    ):
        clone(ID, key)
        if damage:
            edit(key, LAYOUT, damage, window="5")
        env = {"TMUX_BIN": wrapper("tmux-" + key, body + '\nexec "$real" "$@"')} if body else {}
        rc, out, err = snap("restore", key, **env)
        new = restored_line(out)[0]
        check("%s: restored all the same" % label,
              rc == 0 and new is not None and per_window(new) == [4, 2] and sessions()[new][1] == key, (rc, out, err))
        check("... with every pane's text", new is not None and wait_for(lambda: all(len(m) == 1 for m in marks(new))),
              new and marks(new))
        tmux("kill-session", "-t", new or "none")

    clone(ID, "NO-TEXT")
    os.remove(os.path.join(ROOT, "NO-TEXT", "1.2"))
    rc, out, err = snap("restore", "NO-TEXT")
    new = restored_line(out)[0]
    check("a pane's text missing: restored, that pane without it",
          new is not None and per_window(new) == [4, 2]
          and wait_for(lambda: sorted(len(m) for m in marks(new)) == [0, 1, 1, 1, 1, 1]), (rc, err, new and marks(new)))
    tmux("kill-session", "-t", new or "none")
    clone(ID, "NO-CWD")
    edit("NO-CWD", PATH, os.path.join(BASE, "gone"))
    rc, out, err = snap("restore", "NO-CWD")
    new = restored_line(out)[0]
    check("a directory that has gone: that pane starts in the home directory",
          new is not None and wait_for(lambda: {p[3] for w in shape(new) for p in w[5]} == {HOME}), new and shape(new))
    tmux("kill-session", "-t", new or "none")

    for label, key, spoil in (
        ("no records at all", "NO-RECORDS", lambda d: os.remove(os.path.join(d, "panes"))),
        ("records that are not records", "GARBAGE", lambda d: write(os.path.join(d, "panes"), "not a record\n")),
        ("a window size tmux refuses", "BAD-SIZE", lambda d: edit("BAD-SIZE", WIDTH, "wide")),
    ):
        clone(ID, key)
        spoil(os.path.join(ROOT, key))
        rc, out, err = snap("restore", key)
        check("%s: not restored, nothing half-built" % label,
              rc not in (0, NONE) and restored_line(out)[0] is None and sessions() == had, (rc, out, sessions()))

    for n, (label, verb) in enumerate((("a split", "split-window"), ("a window", "new-window"), ("the session", "new-session"))):
        key = "NO-ROOM-%d" % n
        clone(ID, key)
        fails = wrapper("tmux-no%d" % n, 'for a; do [ "$a" = %s ] && exit 1; done\nexec "$real" "$@"' % verb)
        rc, out, err = snap("restore", key, TMUX_BIN=fails)
        check("%s that cannot be made: non-zero, nothing printed on stdout but a file, nothing half-built" % label,
              rc not in (0, NONE) and restored_line(out)[0] is None and sessions() == had, (rc, out, sessions()))
    passes = wrapper("tmux-pass", 'exec "$real" "$@"')
    rc, out, err = snap("restore", ID, TMUX_BIN=passes)
    check("control: the same stand-in without the failure restores", restored_line(out)[1] == "main", (rc, out, err))
    check("the bystander is untouched", sessions().get(bystander) == ("bystander", "") and len(pane_ids(bystander)) == 1)
    kill_server()


def save_safety():
    print("================ save never makes a snapshot worse ========================")
    rc, out, err = snap("save")
    check("no server: succeeds, silently, and starts none",
          rc == 0 and out == "" and err == "" and tmux("ls") == "", (rc, out, err))
    sid = build()
    snap("save")
    good = tree(os.path.join(ROOT, ID))
    pane = pane_ids(sid)[0]
    say(pane, "printf 'MARK-''LATER\\n'", "MARK-LATER")

    # The window is closed after the last capture: everything was read, and the
    # session is gone by the time the snapshot would be swapped in.
    count = os.path.join(BASE, "captures")
    body = ('n=%s\n"$real" "$@"; rc=$?\ncase " $* " in *" capture-pane "*) echo x >>"$n"\n'
            '  [ "$(wc -l <"$n")" -ne "$AT" ] || "$real" kill-session -t "$SID" ;; esac\nexit $rc' % count)
    closing = wrapper("tmux-closing", body)
    for label, at in (("after the last capture", 6), ("after the first capture", 1)):
        if sid not in sessions():
            kill_server()
            sid = build()
            say(pane_ids(sid)[0], "printf 'MARK-''LATER\\n'", "MARK-LATER")
        if os.path.exists(count):
            os.remove(count)
        rc, out, err = snap("save", TMUX_BIN=closing, AT=str(at), SID=sid)
        check("the session closes %s: it was indeed closed" % label, sid not in sessions(), sessions())
        check("and the previous snapshot is intact", tree(os.path.join(ROOT, ID)) == good,
              sorted(tree(os.path.join(ROOT, ID))))
        check("with no leftover beside it", sorted(os.listdir(ROOT)) == ["+lock", "+ran", ID], os.listdir(ROOT))
    kill_server()
    sid = build()
    say(pane_ids(sid)[0], "printf 'MARK-''LATER\\n'", "MARK-LATER")
    if os.path.exists(count):
        os.remove(count)
    snap("save", TMUX_BIN=closing, AT="999", SID=sid)
    check("control: the same save with nothing closed replaces the snapshot",
          "MARK-LATER" in saved(ID))

    # A pane whose replay has not finished printing has nothing to save yet.
    kill_server()
    good = tree(os.path.join(ROOT, ID))
    fifo = os.path.join(BASE, "fifo")
    os.mkfifo(fifo)
    sid = tmux("new-session", "-d", "-P", "-F", "#{session_id}", "--",
               os.path.join(BIN, "tmux-snapshot"), "replay", fifo, "/nonexistent")
    tmux("set-option", "-t", sid, "@sc-term-id", ID)
    time.sleep(0.5)
    rc, out, err = snap("save")
    check("a pane still replaying: the previous snapshot is kept, silently",
          rc == 0 and err == "" and tree(os.path.join(ROOT, ID)) == good, (rc, err))
    with open(fifo, "w") as f:
        f.write("MARK-FIFO\n")
    wait_for(lambda: "MARK-FIFO" in show(sid))
    time.sleep(0.5)
    snap("save")
    check("control: once it has printed, the pane is saved",
          "MARK-FIFO" in saved(ID), tree(os.path.join(ROOT, ID)))

    kill_server()
    new = tmux("new-session", "-d", "-P", "-F", "#{session_id}")
    tmux("set-option", "-t", new, "@sc-term-id", ID)
    snap("save")
    write(OPTOUT, "")
    good = tree(os.path.join(ROOT, ID))
    say(pane_ids(new)[0], "printf 'MARK-''OPTOUT\\n'", "MARK-OPTOUT")
    snap("save")
    check("the opt-out file: nothing is written", tree(os.path.join(ROOT, ID)) == good)
    os.remove(OPTOUT)
    snap("save")
    check("control: without it, it is", tree(os.path.join(ROOT, ID)) != good)

    for name, days in (("OLD-WINDOW", 15), ("RECENT-WINDOW", 13)):
        clone(ID, name)
        then = time.time() - days * 86400
        os.utime(os.path.join(ROOT, name), (then, then))
    snap("save")
    check("a snapshot not written for 15 days is pruned", not os.path.exists(os.path.join(ROOT, "OLD-WINDOW")), os.listdir(ROOT))
    check("control: one of 13 days stays", os.path.isdir(os.path.join(ROOT, "RECENT-WINDOW")), os.listdir(ROOT))

    def aged(name, days=15):
        clone(ID, name)
        then = time.time() - days * 86400
        os.utime(os.path.join(ROOT, name), (then, then))
        return os.path.join(ROOT, name)

    # 14 days is a promise about text on disk, kept when there is nothing else
    # to do: with no session, no server, or the saving opted out.
    for label, setup in (("no server", kill_server), ("a server with no sessions", lambda: (
            tmux("set-option", "-g", "exit-empty", "off", ";", "start-server"))),
            ("the opt-out file", lambda: write(OPTOUT, ""))):
        kill_server()
        setup()
        old = aged("OLD-WINDOW")
        snap("save")
        check("pruned with %s" % label, not os.path.exists(old), os.listdir(ROOT))
        if os.path.exists(OPTOUT):
            os.remove(OPTOUT)
    kill_server()
    elsewhere = os.path.join(BASE, "elsewhere")
    os.rename(ROOT, elsewhere)
    os.symlink(elsewhere, ROOT)
    old, young = aged("OLD-WINDOW"), aged("RECENT-WINDOW", 13)
    snap("save")
    check("pruned when the folder is a link", not os.path.exists(old) and os.path.isdir(young), os.listdir(elsewhere))
    os.remove(ROOT)
    os.rename(elsewhere, ROOT)
    new = tmux("new-session", "-d", "-P", "-F", "#{session_id}")
    tmux("set-option", "-t", new, "@sc-term-id", ID)

    pane = pane_ids(new)[0]
    say(pane, "i=0; while [ $i -lt 40 ]; do echo row-$i; i=$((i+1)); done; printf 'MARK-''END\\n'; clear() { :; }", "MARK-END")
    snap("save", TMUX_SNAPSHOT_LINES="5")
    lines = saved(ID).split("\n")
    check("the line limit keeps the last lines only, and the line under them",
          len(lines) == 7 and lines[-1] == "" and "-- snapshot of 2" in lines[-2] and "row-39" in lines
          and "row-30" not in lines, lines)
    check("with the trailing blank lines of the screen trimmed", lines[-3].strip() != "", lines)
    kill_server()


def long_gap():
    print("================ the 14 days do not run out while nobody saved =============")
    ran = os.path.join(ROOT, "+ran")

    def age(path, days):
        then = os.stat(path).st_mtime - days * 86400
        os.utime(path, (then, then))

    sid = build()
    before, texts = shape(sid), marks(sid)
    snap("save")
    check("the fixture: a save records that it ran", os.path.isfile(ran), os.listdir(ROOT))
    good = tree(os.path.join(ROOT, ID))
    clone(ID, "CLOSED-EARLIER")
    age(os.path.join(ROOT, "CLOSED-EARLIER"), 5)
    kill_server()
    # Twenty days off: everything on disk is that much older, in the same order.
    for name in os.listdir(ROOT):
        age(os.path.join(ROOT, name), 20)
    # The agent's PATH has the Nix profiles first, where `touch` may be GNU's.
    gnu = os.path.join(BASE, "gnu")
    write(os.path.join(gnu, "touch"), '#!/bin/sh\ncase "$1" in -A) echo "touch: invalid option" >&2; exit 1 ;; esac\n'
          'exec /usr/bin/touch "$@"\n', 0o755)
    rc, out, err = snap("save", PATH=gnu + ":" + ENV["PATH"])
    check("open at the last save, then twenty days off: kept", tree(os.path.join(ROOT, ID)) == good,
          (rc, err, os.listdir(ROOT)))
    check("closed five days before that: pruned", not os.path.exists(os.path.join(ROOT, "CLOSED-EARLIER")),
          os.listdir(ROOT))
    rc, out, err = snap("restore", ID)
    new = restored_line(out)[0]
    check("and the kept one is restored",
          new is not None and shape(new) == before and wait_for(lambda: marks(new) == texts),
          (rc, out, err, new and marks(new)))
    kill_server()

    clone(ID, "OLD-WINDOW")
    age(os.path.join(ROOT, "OLD-WINDOW"), 15)
    then = time.time() - 5 * 60
    os.utime(ran, (then, then))
    snap("save")
    check("saved five minutes ago is no gap: a 15-day-old snapshot is pruned",
          not os.path.exists(os.path.join(ROOT, "OLD-WINDOW")), os.listdir(ROOT))

    clone(ID, "OLD-WINDOW")
    age(os.path.join(ROOT, "OLD-WINDOW"), 20)
    os.remove(ran)
    snap("save")
    old = os.path.join(ROOT, "OLD-WINDOW")
    check("no record of a run yet: everything starts its 14 days again",
          os.path.isdir(old) and time.time() - os.stat(old).st_mtime < 60 and os.path.isfile(ran), os.listdir(ROOT))


def running():
    print("================ what was running in a pane ================================")
    fake = os.path.join(BASE, "fake")
    os.makedirs(fake, exist_ok=True)
    os.symlink("/bin/sleep", os.path.join(fake, "claude"))
    sid = tmux("new-session", "-d", "-x", "200", "-y", "50", "-P", "-F", "#{session_id}")
    tmux("set-option", "-t", sid, "@sc-term-id", ID)
    idle = pane_ids(sid)[0]
    prog = tmux("split-window", "-d", "-t", idle, "-P", "-F", "#{pane_id}")
    cl = tmux("split-window", "-d", "-t", prog, "-P", "-F", "#{pane_id}")
    own = tmux("split-window", "-d", "-t", cl, "-P", "-F", "#{pane_id}", "--", "/bin/sleep", "3017")
    tmux("send-keys", "-t", prog, "sleep 3011", "Enter")
    tmux("send-keys", "-t", cl, fake + "/claude 3013", "Enter")

    def fg(pane):
        tty = tmux("display-message", "-p", "-t", pane, "#{pane_tty}")[len("/dev/"):]
        out = subprocess.run(["ps", "-o", "pid=,command=", "-t", tty], capture_output=True, text=True).stdout
        return [l.split(None, 1) for l in out.splitlines()]

    wait_for(lambda: any(c.endswith("claude 3013") for _, c in fg(cl)) and any(c == "sleep 3011" for _, c in fg(prog)))
    pid = next(p for p, c in fg(cl) if c.endswith("claude 3013"))

    def note(n):
        line = saved(ID, n + 1).rstrip("\n").split("\n")[-1].replace("\x1b[0m", "")
        assert "-- snapshot of 2" in line, line
        return line.partition(", was running: ")[2]

    snap("save")
    check("an idle shell: nothing was running", note(0) == "", note(0))
    check("a program in the foreground: its command line", note(1) == "sleep 3011", note(1))
    check("Claude Code with no record of its session: its command line", note(2).endswith("claude 3013"), note(2))
    check("a pane whose own process is the program: its command line", note(3) == "/bin/sleep 3017", note(3))
    for d in (".claude", ".claude-personal"):
        rec = os.path.join(HOME, d, "sessions", pid + ".json")
        write(rec, json.dumps({"pid": int(pid), "sessionId": UUID}))
        shutil.rmtree(os.path.join(ROOT, ID))
        snap("save")
        check("with its record under ~/%s: the exact resume command" % d, note(2) == "claude --resume " + UUID, note(2))
        os.remove(rec)
    write(os.path.join(HOME, ".claude/sessions", pid + ".json"), json.dumps({"pid": int(pid), "sessionId": "x; rm -rf /"}))
    shutil.rmtree(os.path.join(ROOT, ID))
    snap("save")
    check("a record that holds no session id: its command line", note(2).endswith("claude 3013"), note(2))
    kill_server()
    rc, out, err = snap("restore", ID)
    new = restored_line(out)[0]
    check("restore shows what was running",
          new is not None and wait_for(lambda: "was running: sleep 3011" in show(pane_ids(new)[1])), (out, err))
    check("and runs none of it", new is not None and not any("301" in c for p in pane_ids(new) for _, c in fg(p)),
          new and [fg(p) for p in pane_ids(new)])
    kill_server()


class Window:
    """One Terminal window: an interactive zsh on a pty with the hook sourced."""

    def __init__(self, argv=None, start=True, **env):
        base = dict(ENV, TERM_PROGRAM="Apple_Terminal")
        for k, v in env.items():
            if v is None:
                base.pop(k, None)
            else:
                base[k] = v
        self.out = b""
        self.open = True
        self.status = None
        self.pid, self.fd = pty.fork()
        if self.pid == 0:
            os.chdir(HOME)
            if argv:
                os.execve(argv[0], argv, base)
            os.execve(ZSH, ["zsh", "-f", "-i"], base)
        # A later window must not inherit this one's master: its shell, on the
        # way out, would wait for a tty that nobody can drain any more.
        os.set_inheritable(self.fd, False)
        children.append(self)
        if argv:
            return
        end = time.time() + 8.0
        while time.time() < end:
            before = len(self.out)
            self.pump(0.3)
            if self.out and len(self.out) == before:
                break
        if start:
            self.start()

    def start(self):
        os.write(self.fd, ('source %s; print -r -- "SHELL-""READY"\n' % HOOK).encode())

    def pump(self, seconds=0.2):
        if not self.open:
            return
        end = time.time() + seconds
        while time.time() < end:
            r, _, _ = select.select([self.fd], [], [], 0.02)
            if not r:
                continue
            try:
                chunk = os.read(self.fd, 65536)
            except OSError:
                return
            if not chunk:
                return
            self.out += chunk

    def reap(self, seconds):
        end = time.time() + seconds
        while time.time() < end:
            try:
                if os.waitpid(self.pid, os.WNOHANG)[0]:
                    return True
            except OSError:
                return True
            time.sleep(0.05)
        return False

    def close(self):
        if self.open:
            os.close(self.fd)
            self.open = False
        # Bounded both ways: a suite that hangs reads as one still running.
        if self.status is None:
            if not self.reap(3.0):
                os.kill(self.pid, signal.SIGKILL)
                self.reap(3.0)
            self.status = 0


def attached():
    return tmux("list-clients", "-F", "#{session_id}").split()


def option(sid, name):
    return tmux("display-message", "-p", "-t", sid, "#{%s}" % name)


def window(**env):
    """A window that has landed in a session: (window, session id)."""
    had = set(attached())
    w = Window(**env)
    wait_for(lambda: len(set(attached()) - had) == 1)
    return w, (sorted(set(attached()) - had) or [""])[0]


def hook():
    print("================ a restored window gets its panes back =====================")
    sid = build()
    before = shape(sid)
    snap("save")
    clone(ID, "SECOND-ID")
    edit("SECOND-ID", NAME, "0")   # a window's own, not a `main`
    kill_server()

    w, got = window(TERM_SESSION_ID=ID)
    check("the window whose id has a snapshot lands in the restored `main`",
          sessions() == {got: ("main", ID)} and len(pane_ids(got)) == 6, sessions())
    check("`main` is not watched for the window's close", option(got, "@sc-window-tty") == "")
    check("with the saved directories", [p[3] for x in shape(got) for p in x[5]] == [p[3] for x in before for p in x[5]])

    x, second = window(TERM_SESSION_ID="SECOND-ID")
    check("another window's snapshot comes back beside it, as its own session",
          sessions().get(second, ("", ""))[1] == "SECOND-ID" and sessions()[second][0] != "main" and len(pane_ids(second)) == 6,
          sessions())
    check("which is watched as any window's own session is", option(second, "@sc-window-tty") != "")
    time.sleep(2.2)
    x.close()
    check("and ends when its window is closed", wait_for(lambda: second not in sessions()), sessions())

    snap("save")
    good = tree(os.path.join(ROOT, ID))
    y, again = window(TERM_SESSION_ID=ID)
    check("an id a live session carries: a new, single-pane session, not an attach, and not saved",
          again != got and len(pane_ids(again)) == 1 and sessions()[again][1] == "", sessions())
    tmux("kill-session", "-t", got)
    snap("save")
    check("so once the old session has ended its snapshot is still there", tree(os.path.join(ROOT, ID)) == good,
          sorted(tree(os.path.join(ROOT, ID))))
    y.close()
    w.close()
    kill_server()

    for label, env, key in (("no snapshot for its id", {"TERM_SESSION_ID": "FRESH-ID"}, "FRESH-ID"),
                            ("an unacceptable id", {"TERM_SESSION_ID": "a/b"}, ""),
                            ("an id of two dots", {"TERM_SESSION_ID": ".."}, ""),
                            ("no id at all", {}, "")):
        w, got = window(**env)
        check("%s: `main`, one pane, as before" % label,
              sessions() == {got: ("main", key)} and len(pane_ids(got)) == 1, sessions())
        w.close()
        kill_server()

    write(OPTOUT, "")
    w, got = window(TERM_SESSION_ID=ID)
    check("the opt-out file: no restore, and the new session is not saved over the snapshot",
          sessions() == {got: ("main", "")} and len(pane_ids(got)) == 1, sessions())
    w.close()
    os.remove(OPTOUT)
    kill_server()

    # A window with nothing saved can make `main` before the restored one does.
    fresh, first = window(TERM_SESSION_ID="FRESH-ONE")
    clone(ID, "LATE-MAIN")
    late, got = window(TERM_SESSION_ID="LATE-MAIN")
    check("a restored `main` that lost its name is not watched for the window's close",
          got != first and len(pane_ids(got)) == 6 and option(got, "@sc-window-tty") == "", (sessions(), got))
    time.sleep(2.2)
    late.close()
    check("and outlives its window, as it used to", not wait_for(lambda: got not in sessions(), 4.0), sessions())
    fresh.close()
    kill_server()

    # A restart reopens every window at once, onto a server that is not there.
    keys = ["AT-ONCE-%d" % n for n in range(3)]
    for key in keys:
        clone(ID, key)
    trio = [Window(start=False, TERM_SESSION_ID=key) for key in keys]
    for w in trio:
        w.start()
    wait_for(lambda: len(set(attached())) == 3, 20.0)
    got = sessions()
    check("three restored windows at once: each its own panes, and one of them `main`",
          sorted(v[1] for v in got.values()) == keys and [v[0] for v in got.values()].count("main") == 1
          and [len(pane_ids(s)) for s in got] == [6, 6, 6] and len(set(attached())) == 3, got)
    for w in trio:
        w.close()
    kill_server()

    clone(ID, "BROKEN-ID")
    w, got = window(TERM_SESSION_ID="BROKEN-ID",
                    TMUX_BIN=wrapper("tmux-nosplit", 'for a; do [ "$a" = split-window ] && exit 1; done\nexec "$real" "$@"'))
    check("a snapshot that cannot be rebuilt: `main`, one pane, nothing half-built, and not saved",
          sessions() == {got: ("main", "")} and len(pane_ids(got)) == 1, sessions())
    def on_screen():
        # What the client drew: nothing printed before the alternate screen
        # opened is seen until a detach.
        return w.out.split(b"\x1b[?1049h")[-1].decode(errors="replace")

    check("the window says so, inside the session it is attached to",
          wait_for(lambda: "could not be rebuilt" in on_screen() and "BROKEN-ID" in show(got).replace("\n", "")),
          on_screen()[-400:])
    check("and its pane goes on to a shell", say(pane_ids(got)[0], "echo ALIVE-$((40+2))", "ALIVE-42"), show(got))
    good = tree(os.path.join(ROOT, "BROKEN-ID"))
    snap("save")
    check("and the snapshot it was refused is as it was", tree(os.path.join(ROOT, "BROKEN-ID")) == good)
    w.close()
    kill_server()


def replay_alone():
    print("================ replay always ends in a shell ==============================")
    unreadable = os.path.join(BASE, "unreadable")
    write(unreadable, "secret\n", 0o000)
    for label, a, b in (("no files", "/nonexistent", "/nonexistent"), ("unreadable files", unreadable, unreadable),
                        ("directories", BASE, BASE)):
        w = Window(argv=[os.path.join(BIN, "tmux-snapshot"), "replay", a, b])
        time.sleep(0.3)
        os.write(w.fd, b"echo ALIVE-$((1+1))\n")
        check("%s: a shell all the same" % label, wait_for(lambda: b"ALIVE-2" in w.out, 5.0), w.out[-300:])
        w.close()
    for label, key in (("Ctrl-C", b"\x03"), ("Ctrl-\\", b"\x1c")):
        slow = os.path.join(BASE, "slow")
        if not os.path.exists(slow):
            os.mkfifo(slow)   # nobody writes: the printing never ends by itself
        w = Window(argv=[os.path.join(BIN, "tmux-snapshot"), "replay", slow, "/nonexistent"])
        time.sleep(0.5)
        os.write(w.fd, key)
        time.sleep(0.3)
        os.write(w.fd, b"echo ALIVE-$((1+1))\n")
        check("%s while the text is printing: a shell, not a closed pane" % label,
              wait_for(lambda: b"ALIVE-2" in w.out, 5.0), w.out[-300:])
        w.close()
    w = Window(argv=[os.path.join(BIN, "tmux-snapshot"), "replay", "/nonexistent", "/nonexistent"],
               SHELL="/nonexistent/shell")
    time.sleep(0.5)
    os.write(w.fd, b"echo ALIVE-$((1+1))\n")
    check("a SHELL that is not there: a shell all the same", wait_for(lambda: b"ALIVE-2" in w.out, 8.0), w.out[-300:])
    w.close()


def main():
    os.makedirs(HOME)
    # The deployed config's options that decide where a window and a pane can
    # be put (shell.nix); restore must hold under them, not only the defaults.
    conf = os.path.join(BASE, "tmux.conf")
    write(conf, "set -g base-index 1\nsetw -g pane-base-index 1\nset -g renumber-windows on\n")
    write(os.path.join(BIN, "tmux"),
          '#!/bin/sh\nexec "%s" -L "%s" -f "%s" "$@"\n' % (REAL_TMUX, SOCKET, conf), 0o755)
    os.symlink(SCRIPT, os.path.join(BIN, "tmux-snapshot"))
    if not os.access(REAL_TMUX, os.X_OK):
        print("  FAIL  tmux is not installed: this suite needs it")
        sys.exit(1)
    round_trip()
    default_command()
    odd_paths()
    refusals()
    shutil.rmtree(ROOT, ignore_errors=True)
    save_safety()
    shutil.rmtree(ROOT, ignore_errors=True)
    running()
    shutil.rmtree(ROOT, ignore_errors=True)
    unchanged()
    shutil.rmtree(ROOT, ignore_errors=True)
    locked()
    shutil.rmtree(ROOT, ignore_errors=True)
    long_gap()
    shutil.rmtree(ROOT, ignore_errors=True)
    hook()
    replay_alone()


try:
    main()
except Hung as e:
    check(str(e), False)
finally:
    signal.alarm(0)
    for w in children:
        w.close()
    subprocess.run([REAL_TMUX, "-L", SOCKET, "kill-server"], capture_output=True, env=ENV)
    for f in glob.glob(os.path.join(BASE, "unreadable")):
        os.chmod(f, 0o600)
    shutil.rmtree(BASE, ignore_errors=True)

print("\n%d failed" % len(failures))
sys.exit(1 if failures else 0)
