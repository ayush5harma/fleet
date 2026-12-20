"""fleet up: start a dev server, simulator or database once, and let every session reuse it.

`fleet up NAME -- CMD...` returns the setup called NAME in that repository when
it is alive, and otherwise starts CMD detached and records it. Alive means the
process exists and, when a port was given, the port accepts a connection. Every
read of the setup list re-checks that, so a crashed server never looks running.
"""
import json
import os
import signal
import socket
import sqlite3
import subprocess
import sys
import time

from fleetlib import common
from fleetlib.cmd_claim import valid_name
from fleetlib.cmd_sessions import pid_alive, repo_info, repo_key

SUMMARY = "start or reuse a running setup (dev server, simulator, database) after checking it is alive"

# A dev server binds its port some seconds after it starts. Inside this window a
# live process counts as up, or a second session asking a moment after the
# first would start a duplicate. Tunable as `setup_start_grace_s`.
START_GRACE_S = 60

# How long a `fleet up` waits for another session's start of the same repository.
UP_BUSY_S = 20

MIGRATIONS = [(1, [
    "CREATE TABLE setups (name TEXT NOT NULL, repo TEXT NOT NULL, port INTEGER, pid INTEGER NOT NULL, "
    "cmd TEXT NOT NULL, cwd TEXT NOT NULL, log TEXT NOT NULL, started_at REAL NOT NULL, "
    "identity TEXT NOT NULL DEFAULT '', PRIMARY KEY (name, repo))",
])]

USAGE = """usage: fleet up NAME [--port N] [--repo P] [--json] -- CMD...
       fleet down NAME [--repo P]
       fleet setups [--json]
A setup belongs to one repository: --repo, else the working directory's.
"""


def connect():
    conn = common.db()
    common.ensure_schema(conn, "setup", MIGRATIONS)
    return conn


def reap(pid):
    """Collect a child that has exited, so a finished child of this process is not 'alive'."""
    try:
        os.waitpid(pid, os.WNOHANG)
    except (ChildProcessError, OSError):
        pass


def port_open(port):
    # A server told to listen on `localhost` can end up bound to ::1 alone, and
    # probing 127.0.0.1 only read it as dead once the start grace had passed.
    for host in ("127.0.0.1", "::1"):
        try:
            with socket.create_connection((host, int(port)), timeout=1):
                return True
        except (OSError, ValueError):
            continue
    return False


def identity(pid):
    """What a process was started as (ps's start time), or '' when it cannot be read.

    A pid can be reused by an unrelated process once ours is gone, and stopping
    a setup kills its process group, so a recorded pid is trusted only while
    this still matches what was recorded at start. A row with no identity cannot
    be told from a stranger's process, so it is never trusted.
    """
    status, out, _ = common.run(["/bin/ps", "-o", "lstart=", "-p", str(pid)], timeout=2)
    return out.strip() if status == 0 else ""


def is_ours(row):
    reap(row["pid"])
    if not pid_alive(row["pid"]):
        return False
    return bool(row["identity"]) and identity(row["pid"]) == row["identity"]


def state_of(row):
    """'up', 'starting' or None (dead) for a setups row."""
    if not is_ours(row):
        return None
    if row["port"] is None or port_open(row["port"]):
        return "up"
    grace = common.policy().get("setup_start_grace_s", START_GRACE_S)
    return "starting" if common.now() - row["started_at"] < grace else None


def stop(pid):
    """Stop the process group the setup started, politely first."""
    for sig, wait in ((signal.SIGTERM, 3.0), (signal.SIGKILL, 1.0)):
        try:
            os.killpg(pid, sig)
        except (ProcessLookupError, PermissionError):
            try:
                os.kill(pid, sig)
            except OSError:
                return
        deadline = time.monotonic() + wait
        while time.monotonic() < deadline:
            reap(pid)
            if not pid_alive(pid):
                return
            time.sleep(0.05)


def view(row, state):
    return {"name": row["name"], "repo": row["repo"] or None, "port": row["port"], "pid": row["pid"],
            "cmd": json.loads(row["cmd"]), "started_at": int(row["started_at"]), "state": state}


def live_setups(conn):
    """Every setup that is alive now. Dead entries are deleted on the way."""
    live = []
    for row in conn.execute("SELECT * FROM setups ORDER BY started_at").fetchall():
        state = state_of(row)
        if state:
            live.append(view(row, state))
        else:
            with conn:
                conn.execute("DELETE FROM setups WHERE name = ? AND repo = ?", (row["name"], row["repo"]))
    return live


def split_command(argv):
    if "--" not in argv:
        return argv, []
    i = argv.index("--")
    return argv[:i], argv[i + 1:]


def up(argv):
    head, command = split_command(argv)
    if not head or head[0].startswith("-") or not command:
        sys.stderr.write(USAGE)
        return 2
    name, port, repo, as_json, i = head[0], None, None, False, 1
    if not valid_name(name):
        sys.stderr.write("fleet: a setup name takes 1 to 80 of letters, digits, space and . _ / : - only\n")
        return 2
    while i < len(head):
        if head[i] == "--json":
            as_json = True
            i += 1
        elif head[i] in ("--port", "--repo") and i + 1 < len(head):
            if head[i] == "--port":
                try:
                    port = int(head[i + 1])
                except ValueError:
                    sys.stderr.write("fleet: --port is a number\n")
                    return 2
            else:
                repo = head[i + 1]
            i += 2
        else:
            sys.stderr.write(USAGE)
            return 2
    # The setup is keyed by the main checkout of the repository asked about (the
    # working directory's when --repo is absent: a setup with no repository was one
    # global name, so one repository reused or stopped another's server), but it
    # starts in that path's own top level, which for a worktree is the worktree.
    where = os.path.realpath(common.expand(repo or os.getcwd()))
    top, key = repo_info(where)
    repo, cwd = key or where, top or where
    try:
        conn = connect()
        # A start can wait on another session's (up to a wedged server's stop).
        conn.execute("PRAGMA busy_timeout=%d" % (UP_BUSY_S * 1000))
        return start_or_reuse(conn, name, port, repo, cwd, command, as_json)
    except sqlite3.Error as error:
        sys.stderr.write("fleet: the setup list is busy or unreadable (%s); try again\n" % error)
        return 1


def start_or_reuse(conn, name, port, repo, cwd, command, as_json):
    """Return the live setup NAME in REPO, or start CMD for it: exactly one winner.

    The select, the start and the insert are ONE write transaction (2026-12-13,
    review). They used to be three steps with no lock between them, so two
    sessions asking at once both found no row and both started a server; the
    second INSERT then failed with an uncaught IntegrityError and its server
    kept running on the port, untracked. BEGIN IMMEDIATE takes the write lock
    before the select, so the second caller waits here and then finds the
    first one's row, and answers with it exactly as a later call would.
    """
    conn.isolation_level = None   # explicit transactions: `with conn` would commit this one early
    conn.execute("BEGIN IMMEDIATE")
    try:
        row = conn.execute("SELECT * FROM setups WHERE name = ? AND repo = ?", (name, repo)).fetchone()
        if row:
            state = state_of(row)
            if state:
                conn.execute("COMMIT")
                return report(view(row, state), False, as_json)
            # Alive but never bound its port: it is wedged, and a second copy must not pile onto it.
            if is_ours(row):
                stop(row["pid"])
            conn.execute("DELETE FROM setups WHERE name = ? AND repo = ?", (name, repo))
        logs = common.ensure_dir(os.path.join(common.state_dir(), "setups"))
        log = os.path.join(logs, "%s-%d.log" % ("".join(c if c.isalnum() else "_" for c in name), int(common.now())))
        try:
            with open(log, "ab") as handle:
                child = subprocess.Popen(command, cwd=cwd, stdin=subprocess.DEVNULL, stdout=handle, stderr=handle,
                                         start_new_session=True)
        except OSError as error:
            sys.stderr.write("fleet: could not start %s: %s\n" % (command[0], error))
            return 1
        started = identity(child.pid)
        if not started:
            time.sleep(0.1)
            started = identity(child.pid)
        if not started:
            # is_ours() never trusts a row with no identity, so recording this one would
            # leave it running with the next `fleet up` starting a second copy. It is our
            # own unreaped child, so stopping it cannot hit a reused pid.
            stop(child.pid)
            sys.stderr.write("fleet: could not read the start time of %s, so it cannot be tracked; stopped it\n" % command[0])
            return 1
        try:
            conn.execute("INSERT INTO setups (name, repo, port, pid, cmd, cwd, log, started_at, identity) "
                         "VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?)",
                         (name, repo, port, child.pid, json.dumps(command), cwd, log, common.now(), started))
        except sqlite3.Error:
            # Untracked, it would run on for ever: it is ours and unreaped, so stop it.
            stop(child.pid)
            raise
        row = conn.execute("SELECT * FROM setups WHERE name = ? AND repo = ?", (name, repo)).fetchone()
        conn.execute("COMMIT")
        return report(view(row, "starting" if port else "up"), True, as_json)
    finally:
        if conn.in_transaction:
            conn.execute("ROLLBACK")


def report(setup, started, as_json):
    if as_json:
        common.emit(dict(setup, reused=not started))
    else:
        print("%s %s (pid %d%s)" % ("started" if started else "reusing", setup["name"], setup["pid"],
                                    ", port %d" % setup["port"] if setup["port"] else ""))
    return 0


def down(argv):
    if not argv or argv[0].startswith("-"):
        sys.stderr.write(USAGE)
        return 2
    name, rest = argv[0], argv[1:]
    if rest and (len(rest) != 2 or rest[0] != "--repo"):
        sys.stderr.write(USAGE)
        return 2
    # Like `up`, a down is for one repository: the given one, else the working
    # directory's. A row with no repository is an older global setup, which any
    # repository may still stop.
    repo = repo_key(rest[1] if rest else os.getcwd())
    conn = connect()
    rows = [r for r in conn.execute("SELECT * FROM setups WHERE name = ?", (name,)).fetchall()
            if r["repo"] in (repo, "")]
    if not rows:
        sys.stderr.write("fleet: no setup called %s\n" % name)
        return 1
    for row in rows:
        if is_ours(row):
            stop(row["pid"])
        with conn:
            conn.execute("DELETE FROM setups WHERE name = ? AND repo = ?", (row["name"], row["repo"]))
        print("stopped %s (pid %d)" % (row["name"], row["pid"]))
    return 0


def main(argv):
    return up(argv)
