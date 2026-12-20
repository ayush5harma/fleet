"""fleet spare: work that waits for allowance that would otherwise expire unused.

    fleet spare add --repo DIR [--name N] [--model M] [--effort E] [--mode MODE]
                    (--prompt TEXT | --prompt-file FILE|-) [--json]
    fleet spare list [--all] [--json]
    fleet spare run [--dry-run] [--json]

A task filed with `claude-task --when-spare` lands in the queue. `run` (a
launchd job calls it every few minutes) starts queued items one at a time
through `claude-task`, and only while `fleet quota order` shows a Claude
account in `drain` or `catch-up`: the two states in which unspent allowance is
about to be lost or is behind its line. When the
queue is empty it takes the next due entry of the standing upkeep list
(fleet-upkeep.json, rendered to upkeep.json in the config directory) and
queues that. Nothing here runs while `fleet pause` is in force.

`run` starts each item with FLEET_REQUIRE_ROUTE=1: claude-task then refuses (exit
75, or 3 when the router holds every login) instead of failing open onto
whatever login the launchd job happens to have, and the item stays queued.

One run at a time. `run` holds an exclusive lock on `spare.lock` in the state
directory for its whole length, so a manual run during the launchd one stops at
"another run is in progress" instead of reading the same queued row. An item is
`starting` from the moment a run claims it until claude-task has returned, and
a `starting` item found by the next run (the process died mid-start; nobody can
say whether the session came up) is marked failed and never dispatched again.

The heavy slots. The cap on concurrent spare sessions is the policy's
`heavy_slots`, counted over the items this command started and whose lease
(`spare_lease_seconds`, three hours: a dispatched session runs unattended for
well under that) has not ended. `fleet slot` is taken for the start itself
(the worktree and the session boot are the heavy burst, and a build another
agent is running shares those slots) and released as soon as claude-task has
returned. The session is Claude's to run after that, and the slot's owner
process is this command, which has exited by then, so holding it for the
session would not have lasted anyway.

Seams for tests: FLEET_FAKE_QUOTA_ORDER names a JSON file used instead of
`fleet quota order`; FLEET_FAKE_SLOT names a JSON file {"free": N} used
instead of `fleet slot` (acquire takes one, release gives it back).
"""
import argparse
import fcntl
import json
import os
import re
import shutil
import sys

from fleetlib import common

SUMMARY = "the spare queue and the standing upkeep list (add, list, run)"

HERE = os.path.dirname(os.path.realpath(__file__))
FLEET_PY = os.path.join(HERE, "..", "..", "fleet.py")
CLAUDE_TASK_SH = os.path.join(HERE, "..", "..", "claude-task.sh")
REPO_UPKEEP = os.path.join(HERE, "..", "..", "..", "fleet-upkeep.json")

LEASE_SECONDS = 3 * 3600
SPARE_STATES = ("drain", "catch-up")

# claude-task's own statuses for "the router did not place this work": 3 is the
# router holding every login, 75 is FLEET_REQUIRE_ROUTE finding no answer. Neither
# is a fault of the item, so it goes back to the queue for the next run.
NOT_ROUTED = (3, 75)

MIGRATIONS = [(1, [
    "CREATE TABLE spare_queue ("
    "id INTEGER PRIMARY KEY AUTOINCREMENT, added_at REAL NOT NULL, repo TEXT NOT NULL, name TEXT NOT NULL, "
    "prompt TEXT NOT NULL, model TEXT, effort TEXT, mode TEXT, source TEXT NOT NULL DEFAULT 'user', "
    "upkeep_id TEXT, status TEXT NOT NULL DEFAULT 'queued', started_at REAL, note TEXT)",
    "CREATE INDEX spare_queue_status ON spare_queue (status, id)",
    "CREATE TABLE spare_upkeep (upkeep_id TEXT PRIMARY KEY, last_queued_at REAL NOT NULL)",
])]


def connect():
    conn = common.db()
    common.ensure_schema(conn, "spare", MIGRATIONS)
    return conn


def fleet_argv(*args):
    """Our own dispatcher by path, so a call works whatever is on PATH."""
    return [sys.executable, os.path.realpath(FLEET_PY)] + list(args)


def slug(text):
    return re.sub(r"[^a-z0-9]+", "-", text.lower()).strip("-")[:40] or "task"


# ----------------------------------------------------------------- the seams

def spare_accounts():
    """Claude accounts that may take automatic work and are in drain or catch-up, or None when unknown.

    Only Claude: claude-task starts a Claude session, so allowance on another
    tool that is about to expire is not something this queue can spend. An
    answer that cannot be read is no capacity, because automatic work needs
    positive evidence, not the absence of a refusal.
    """
    fixture = os.environ.get("FLEET_FAKE_QUOTA_ORDER")
    if fixture:
        answer = common.load_json(fixture, None)
    else:
        status, out, _ = common.run(
            fleet_argv("quota", "order", "--role", "implement", "--delegated", "--json"), timeout=20)
        try:
            answer = json.loads(out) if status == 0 else None
        except ValueError:
            answer = None
    if not isinstance(answer, dict) or not isinstance(answer.get("accounts"), list):
        return None
    return [a for a in answer["accounts"]
            if isinstance(a, dict) and a.get("tool") == "claude" and a.get("state") in SPARE_STATES]


def slot_acquire(owner):
    fixture = os.environ.get("FLEET_FAKE_SLOT")
    if fixture:
        state = common.load_json(fixture, {}) or {}
        free = int(state.get("free", 0))
        if free <= 0:
            return False
        state["free"] = free - 1
        common.atomic_write_json(fixture, state)
        return True
    status, _, _ = common.run(
        fleet_argv("slot", "acquire", "--owner", owner, "--pid", str(os.getpid()), "--wait", "0"), timeout=20)
    return status == 0


def slot_release(owner):
    fixture = os.environ.get("FLEET_FAKE_SLOT")
    if fixture:
        state = common.load_json(fixture, {}) or {}
        state["free"] = int(state.get("free", 0)) + 1
        common.atomic_write_json(fixture, state)
        return
    common.run(fleet_argv("slot", "release", "--owner", owner), timeout=20)


# ------------------------------------------------------------------- upkeep

def cadence_seconds(text):
    """'daily', 'weekly', '6h' or '3d' in seconds; None for anything else."""
    text = str(text or "").strip().lower()
    if text == "daily":
        return 24 * 3600
    if text == "weekly":
        return 7 * 24 * 3600
    match = re.fullmatch(r"(\d+)([hd])", text)
    if match and int(match.group(1)) > 0:
        return int(match.group(1)) * (3600 if match.group(2) == "h" else 86400)
    return None


def upkeep_entries():
    """The standing list: the rendered copy, else the one in the checkout."""
    for path in (os.path.join(common.config_dir(), "upkeep.json"), os.path.realpath(REPO_UPKEEP)):
        data = common.load_json(path, None)
        if isinstance(data, dict) and isinstance(data.get("entries"), list):
            return [e for e in data["entries"] if isinstance(e, dict) and e.get("id") and e.get("prompt")]
    return []


def upkeep_view(conn):
    now = common.now()
    rows = {r["upkeep_id"]: r["last_queued_at"] for r in conn.execute("SELECT * FROM spare_upkeep")}
    view = []
    for entry in upkeep_entries():
        every = cadence_seconds(entry.get("cadence"))
        last = rows.get(entry["id"])
        due = every is not None and (last is None or now - last >= every)
        view.append({"id": entry["id"], "enabled": bool(entry.get("enabled")), "cadence": entry.get("cadence"),
                     "last_queued_at": last, "due": bool(entry.get("enabled")) and due,
                     "repo": entry.get("repo"), "valid": every is not None})
    return view


def queue_next_upkeep(conn):
    """File the first due, enabled entry that has no item still waiting or running. Returns its row id or None."""
    now = common.now()
    for entry in upkeep_entries():
        if not entry.get("enabled"):
            continue
        every = cadence_seconds(entry.get("cadence"))
        if every is None:
            continue
        row = conn.execute("SELECT last_queued_at FROM spare_upkeep WHERE upkeep_id = ?", (entry["id"],)).fetchone()
        if row and now - row["last_queued_at"] < every:
            continue
        if conn.execute("SELECT 1 FROM spare_queue WHERE upkeep_id = ? AND status IN ('queued', 'starting', 'running')",
                        (entry["id"],)).fetchone():
            continue
        repo = entry.get("repo") or common.paths_env().get("SC_SYSTEM_REPO")
        if not repo:
            continue  # an entry names its repo, or paths.env declares the checkout
        with conn:
            cursor = conn.execute(
                "INSERT INTO spare_queue (added_at, repo, name, prompt, model, effort, mode, source, upkeep_id) "
                "VALUES (?, ?, ?, ?, ?, ?, ?, 'upkeep', ?)",
                (now, common.expand(repo), "upkeep-" + slug(entry["id"]),
                 entry["prompt"], None, None, "auto", entry["id"]))
            conn.execute(
                "INSERT INTO spare_upkeep (upkeep_id, last_queued_at) VALUES (?, ?) "
                "ON CONFLICT(upkeep_id) DO UPDATE SET last_queued_at = excluded.last_queued_at", (entry["id"], now))
        return cursor.lastrowid
    return None


# ----------------------------------------------------------------- commands

def row_view(row):
    return {"id": row["id"], "name": row["name"], "repo": row["repo"], "status": row["status"],
            "source": row["source"], "upkeep_id": row["upkeep_id"], "added_at": int(row["added_at"]),
            "started_at": int(row["started_at"]) if row["started_at"] else None, "note": row["note"]}


def cmd_add(argv):
    parser = argparse.ArgumentParser(prog="fleet spare add")
    parser.add_argument("--repo", required=True)
    parser.add_argument("--name")
    parser.add_argument("--model")
    parser.add_argument("--effort")
    parser.add_argument("--mode", default="auto")
    parser.add_argument("--json", action="store_true")
    source = parser.add_mutually_exclusive_group(required=True)
    source.add_argument("--prompt")
    source.add_argument("--prompt-file")
    args = parser.parse_args(argv)
    if args.prompt_file == "-":
        prompt = sys.stdin.read()
    elif args.prompt_file:
        try:
            with open(args.prompt_file, encoding="utf-8") as handle:
                prompt = handle.read()
        except OSError as error:
            common.die("cannot read %s: %s" % (args.prompt_file, error))
    else:
        prompt = args.prompt
    prompt = prompt.strip()
    if not prompt:
        common.die("the task is empty")
    conn = connect()
    name = args.name or slug(prompt)
    with conn:
        cursor = conn.execute(
            "INSERT INTO spare_queue (added_at, repo, name, prompt, model, effort, mode) VALUES (?, ?, ?, ?, ?, ?, ?)",
            (common.now(), os.path.abspath(common.expand(args.repo)), name, prompt, args.model, args.effort, args.mode))
    common.log_event("spare-add", id=cursor.lastrowid, name=name)
    if args.json:
        common.emit({"id": cursor.lastrowid, "name": name, "status": "queued"})
    else:
        print("queued #%d: %s" % (cursor.lastrowid, name))
    return 0


def cmd_list(argv):
    parser = argparse.ArgumentParser(prog="fleet spare list")
    parser.add_argument("--all", action="store_true")
    parser.add_argument("--json", action="store_true")
    args = parser.parse_args(argv)
    conn = connect()
    where = "" if args.all else "WHERE status IN ('queued', 'starting', 'running')"
    queue = [row_view(r) for r in conn.execute("SELECT * FROM spare_queue %s ORDER BY id" % where)]
    upkeep = upkeep_view(conn)
    if args.json:
        common.emit({"queue": queue, "upkeep": upkeep})
        return 0
    if not queue:
        print("queue: empty")
    for item in queue:
        print("#%-4d %-8s %-8s %s  (%s)" % (item["id"], item["status"], item["source"], item["name"], item["repo"]))
    for entry in upkeep:
        state = "off" if not entry["enabled"] else ("due" if entry["due"] else "waiting")
        print("upkeep %-18s %-8s every %s" % (entry["id"], state, entry["cadence"]))
    return 0


def take_lock():
    """The exclusive run lock, or None when another run holds it. Released when the process ends."""
    handle = open(os.path.join(common.ensure_dir(common.state_dir()), "spare.lock"), "a")
    try:
        fcntl.flock(handle, fcntl.LOCK_EX | fcntl.LOCK_NB)
    except OSError:
        handle.close()
        return None
    return handle


def fail_interrupted_starts(conn):
    """Under the lock no start is in flight, so an item still `starting` lost its run mid-dispatch."""
    with conn:
        conn.execute("UPDATE spare_queue SET status = 'failed', note = ? WHERE status = 'starting'",
                     ("interrupted while starting; look in `claude agents` before filing it again",))


def expire_leases(conn):
    """A running item whose lease ended is done as far as the heavy-slot count goes."""
    cutoff = common.now() - float(common.policy().get("spare_lease_seconds", LEASE_SECONDS))
    with conn:
        conn.execute("UPDATE spare_queue SET status = 'done', note = COALESCE(note, '') || ' (lease ended)' "
                     "WHERE status = 'running' AND started_at < ?", (cutoff,))


def dispatch(item):
    """claude-task for one item. Returns (outcome, one line of what happened).

    The outcome is "started", "requeue" (the router did not place the work: the
    item waits) or "failed". FLEET_REQUIRE_ROUTE=1 makes claude-task refuse
    rather than fail open: this runs from launchd with no CLAUDE_CONFIG_DIR, so
    a session started without the router's answer would run on the extended
    login whatever its state, spending a reserve the policy holds."""
    command = shutil.which("claude-task")
    argv = [command] if command else ["bash", os.path.realpath(CLAUDE_TASK_SH)]
    argv += ["-r", item["repo"], "-n", item["name"], "-p", item["mode"] or "auto"]
    if item["model"]:
        argv += ["-m", item["model"]]
    if item["effort"]:
        argv += ["-e", item["effort"]]
    # `--` first: a prompt that begins with a dash is the task, not an option.
    argv += ["--", item["prompt"]]
    status, out, err = common.run(argv, timeout=180, env=dict(os.environ, FLEET_REQUIRE_ROUTE="1"))
    text = (out or err).strip().splitlines()
    line = (text[-1] if text else "no output")[:300]
    if status in NOT_ROUTED:
        return "requeue", ((err or out).strip().splitlines() or [line])[0][:300]
    if status != 0:
        return "failed", line
    # claude-task ends a real dispatch with `dispatched "<name>" in <repo> ...`.
    # Exit 0 without that line is help text or a bare refusal: nothing started.
    dispatched = [t for t in (out or "").splitlines() if t.startswith("dispatched ")]
    if not dispatched:
        return "failed", ("claude-task dispatched nothing (exit 0, no 'dispatched' line): " + line)[:300]
    return "started", dispatched[-1][:300]


def cmd_run(argv):
    parser = argparse.ArgumentParser(prog="fleet spare run")
    parser.add_argument("--dry-run", action="store_true")
    parser.add_argument("--json", action="store_true")
    args = parser.parse_args(argv)
    started, stopped = [], None
    conn = connect()
    lock = None if args.dry_run else take_lock()
    if common.paused():
        stopped = "fleet is paused"
    elif not args.dry_run and lock is None:
        stopped = "another fleet spare run is in progress"
    else:
        if not args.dry_run:
            fail_interrupted_starts(conn)
        expire_leases(conn)
        cap = max(0, int(common.policy()["heavy_slots"]))
        while stopped is None:
            running = conn.execute("SELECT COUNT(*) FROM spare_queue WHERE status IN ('running', 'starting')").fetchone()[0]
            if running >= cap:
                stopped = "the heavy slots are taken (%d of %d running)" % (running, cap)
                break
            accounts = spare_accounts()
            if not accounts:
                stopped = ("no Claude account is in drain or catch-up" if accounts is not None
                           else "the quota order could not be read")
                break
            row = conn.execute("SELECT * FROM spare_queue WHERE status = 'queued' ORDER BY id LIMIT 1").fetchone()
            if row is None:
                # Standing work only when nothing a person asked for is waiting.
                queued = queue_next_upkeep(conn) if not args.dry_run else None
                if queued is None:
                    stopped = "the queue is empty and no upkeep is due"
                    break
                row = conn.execute("SELECT * FROM spare_queue WHERE id = ?", (queued,)).fetchone()
            if args.dry_run:
                started.append(dict(row_view(row), dry_run=True))
                stopped = "dry run: would start the first queued item"
                break
            owner = "spare-%d" % row["id"]
            if not slot_acquire(owner):
                stopped = "no free heavy slot"
                break
            # Claimed before the call, because the call takes seconds.
            with conn:
                claimed = conn.execute("UPDATE spare_queue SET status = 'starting', started_at = ? "
                                       "WHERE id = ? AND status = 'queued'", (common.now(), row["id"])).rowcount
            if not claimed:
                slot_release(owner)
                continue
            try:
                outcome, line = dispatch(row)
            finally:
                slot_release(owner)
            if outcome == "requeue":
                # Nothing was started: the item goes back to the queue for the next run.
                with conn:
                    conn.execute("UPDATE spare_queue SET status = 'queued', started_at = NULL, note = ? WHERE id = ?",
                                 (line, row["id"]))
                common.log_event("spare-start", id=row["id"], name=row["name"], ok=False, requeued=True)
                stopped = "claude-task did not route #%d, left queued: %s" % (row["id"], line)
                break
            ok = outcome == "started"
            with conn:
                if ok:
                    conn.execute("UPDATE spare_queue SET status = 'running', started_at = ?, note = ? WHERE id = ?",
                                 (common.now(), line, row["id"]))
                else:
                    conn.execute("UPDATE spare_queue SET status = 'failed', note = ? WHERE id = ?", (line, row["id"]))
            common.log_event("spare-start", id=row["id"], name=row["name"], ok=ok)
            started.append(dict(row_view(conn.execute("SELECT * FROM spare_queue WHERE id = ?",
                                                      (row["id"],)).fetchone())))
            if not ok:
                stopped = "claude-task failed for #%d: %s" % (row["id"], line)
    result = {"started": started, "stopped": stopped}
    if args.json:
        common.emit(result)
    else:
        for item in started:
            print("started #%d %s (%s)" % (item["id"], item["name"], item["status"]))
        print("spare: %s" % stopped)
    return 0


COMMANDS = {"add": cmd_add, "list": cmd_list, "run": cmd_run}


def main(argv):
    if not argv or argv[0] not in COMMANDS:
        sys.stderr.write("usage: fleet spare add|list|run (see the module docstring)\n")
        return 2
    return COMMANDS[argv[0]](argv[1:])
