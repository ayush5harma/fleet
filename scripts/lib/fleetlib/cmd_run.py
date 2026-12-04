"""fleet run: one record per piece of delegated work, so the routing numbers can be tuned.

A record says which role ran on which tool, account, model and effort, with
which MCP servers, how long it took, how it ended and whether the checks
passed. `fleet export` writes these to the hive as plain files.
"""
import json
import sys

from fleetlib import common

SUMMARY = "record or list run records: role, tool, account, model, effort, servers, duration, usage, checks"

MIGRATIONS = [(1, [
    "CREATE TABLE runs (id INTEGER PRIMARY KEY AUTOINCREMENT, at REAL NOT NULL, role TEXT NOT NULL, tool TEXT NOT NULL, "
    "account TEXT, model TEXT, effort TEXT, servers TEXT NOT NULL, duration REAL NOT NULL, exit_code INTEGER NOT NULL, "
    "checks TEXT NOT NULL, usage TEXT NOT NULL)",
    "CREATE INDEX runs_at ON runs (at)",
])]

USAGE = """usage: fleet run record --role R --tool T --account A --model M --effort E [--servers a,b]
                        --duration S --exit N [--checks pass|fail|none] [--usage-json J]
       fleet run list --json [--since EPOCH]
"""

VALUED = {"--role", "--tool", "--account", "--model", "--effort", "--servers", "--duration", "--exit",
          "--checks", "--usage-json", "--since"}


def connect():
    conn = common.db()
    common.ensure_schema(conn, "run", MIGRATIONS)
    return conn


def view(row):
    return {"id": row["id"], "at": int(row["at"]), "role": row["role"], "tool": row["tool"],
            "account": row["account"], "model": row["model"], "effort": row["effort"],
            "servers": json.loads(row["servers"]), "duration": row["duration"], "exit": row["exit_code"],
            "checks_passed": {"pass": True, "fail": False}.get(row["checks"]), "usage": json.loads(row["usage"])}


def record(options):
    for key in ("--role", "--tool", "--duration", "--exit"):
        if options.get(key) is None:
            sys.stderr.write("fleet: run record needs %s\n%s" % (key, USAGE))
            return 2
    checks = options.get("--checks", "none")
    if checks not in ("pass", "fail", "none"):
        sys.stderr.write("fleet: --checks is pass, fail or none\n")
        return 2
    try:
        duration, code = float(options["--duration"]), int(options["--exit"])
        usage = json.loads(options.get("--usage-json") or "{}")
    except ValueError as error:
        sys.stderr.write("fleet: bad number or --usage-json: %s\n" % error)
        return 2
    if not isinstance(usage, dict):
        sys.stderr.write("fleet: --usage-json is a JSON object\n")
        return 2
    servers = [s for s in (options.get("--servers") or "").split(",") if s]
    conn = connect()
    with conn:
        cursor = conn.execute(
            "INSERT INTO runs (at, role, tool, account, model, effort, servers, duration, exit_code, checks, usage) "
            "VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)",
            (common.now(), options["--role"], options["--tool"], options.get("--account"), options.get("--model"),
             options.get("--effort"), json.dumps(servers), duration, code, checks, json.dumps(usage, sort_keys=True)))
    print("recorded run %d" % cursor.lastrowid)
    return 0


def main(argv):
    if not argv or argv[0] not in ("record", "list"):
        sys.stderr.write(USAGE)
        return 2
    options, i = {}, 1
    while i < len(argv):
        if argv[i] == "--json":
            options["--json"] = True
            i += 1
        elif argv[i] in VALUED and i + 1 < len(argv):
            options[argv[i]] = argv[i + 1]
            i += 2
        else:
            sys.stderr.write(USAGE)
            return 2
    if argv[0] == "record":
        return record(options)
    try:
        since = float(options.get("--since") or 0)
    except ValueError:
        sys.stderr.write("fleet: --since is epoch seconds\n")
        return 2
    rows = connect().execute("SELECT * FROM runs WHERE at >= ? ORDER BY at, id", (since,)).fetchall()
    runs = [view(r) for r in rows]
    if "--json" in options:
        common.emit({"runs": runs})
    else:
        for r in runs:
            print("%d  %s  %s/%s  %s %s  %.0fs  exit %d  checks %s" % (
                r["id"], r["role"], r["tool"], r["account"] or "-", r["model"] or "-", r["effort"] or "-",
                r["duration"], r["exit"], {True: "pass", False: "fail", None: "none"}[r["checks_passed"]]))
    return 0
