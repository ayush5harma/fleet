"""fleet slot: a small number of heavy jobs at a time on this Mac.

A heavy job (a full build, a simulator, an end-to-end suite) takes a slot first
and releases it after. A slot whose owner process is gone is reclaimed by the
next reader, so a crashed session cannot hold one for ever.
"""
import os
import sys
import time

from fleetlib import common
from fleetlib.cmd_sessions import pid_alive

SUMMARY = "take or release one of the heavy-job slots (acquire --owner ID [--wait S], release --owner ID)"

# A slot held this long is reclaimed even when its owner process is alive: an
# agent session lives for days and a slot it forgot to release would otherwise
# block every heavy job until the session ends. Tunable as `slot_max_hold_s`.
MAX_HOLD_S = 6 * 3600

MIGRATIONS = [(1, [
    "CREATE TABLE slots (owner TEXT PRIMARY KEY, pid INTEGER NOT NULL, acquired_at REAL NOT NULL)",
])]

USAGE = """usage: fleet slot acquire --owner ID [--pid N] [--wait S]
       fleet slot release --owner ID
exit status of acquire: 0 got a slot, 3 none free within --wait
The owner process (--pid, else ID when it is a number, else the caller's parent) is
watched: when it exits the slot is free again.
"""


def connect():
    conn = common.db()
    common.ensure_schema(conn, "slot", MIGRATIONS)
    conn.isolation_level = None  # autocommit: acquire opens its own transaction
    return conn


def held(conn):
    """Slots in use now, after reclaiming those whose owner is gone or has held one too long."""
    now = common.now()
    limit = common.policy().get("slot_max_hold_s", MAX_HOLD_S)
    live = []
    for row in conn.execute("SELECT * FROM slots ORDER BY acquired_at").fetchall():
        if pid_alive(row["pid"]) and now - row["acquired_at"] < limit:
            live.append({"owner": row["owner"], "pid": row["pid"], "acquired_at": int(row["acquired_at"])})
        else:
            conn.execute("DELETE FROM slots WHERE owner = ?", (row["owner"],))
    return live


def total():
    return max(0, int(common.policy()["heavy_slots"]))


def try_acquire(conn, owner, pid):
    """True when `owner` holds a slot afterwards. One transaction, so two callers cannot both take the last."""
    conn.execute("BEGIN IMMEDIATE")
    try:
        in_use = held(conn)
        if owner in {r["owner"] for r in in_use}:
            conn.execute("UPDATE slots SET pid = ? WHERE owner = ?", (pid, owner))
            ok = True
        elif len(in_use) < total():
            conn.execute("INSERT INTO slots (owner, pid, acquired_at) VALUES (?, ?, ?)", (owner, pid, common.now()))
            ok = True
        else:
            ok = False
        conn.execute("COMMIT")
        return ok
    except BaseException:
        conn.execute("ROLLBACK")
        raise


def main(argv):
    if not argv or argv[0] not in ("acquire", "release"):
        sys.stderr.write(USAGE)
        return 2
    options, i = {}, 1
    while i < len(argv):
        if argv[i] in ("--owner", "--pid", "--wait") and i + 1 < len(argv):
            options[argv[i]] = argv[i + 1]
            i += 2
        else:
            sys.stderr.write(USAGE)
            return 2
    owner = options.get("--owner")
    if not owner:
        sys.stderr.write(USAGE)
        return 2
    conn = connect()
    if argv[0] == "release":
        changed = conn.execute("DELETE FROM slots WHERE owner = ?", (owner,)).rowcount
        if not changed:
            sys.stderr.write("fleet: %s holds no slot\n" % owner)
        return 0
    try:
        pid = int(options.get("--pid") or (owner if owner.isdigit() else os.getppid()))
        wait = float(options.get("--wait") or 0)
    except ValueError:
        sys.stderr.write(USAGE)
        return 2
    deadline = time.monotonic() + wait
    while True:
        if try_acquire(conn, owner, pid):
            print("slot acquired: %s" % owner)
            return 0
        if time.monotonic() >= deadline:
            sys.stderr.write("fleet: all %d heavy slots are busy\n" % total())
            return 3
        time.sleep(min(0.5, max(0.05, deadline - time.monotonic())))
