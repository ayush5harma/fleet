"""fleet claim: say which area of a repository a session is working on.

A claim is advice between sessions, not a lock: it expires on its own, a
heartbeat extends it, and an expired claim is never shown. Two sessions on one
repository that read `fleet claim list` before editing can avoid each other.
"""
import re
import sys
import unicodedata

from fleetlib import common
from fleetlib.cmd_sessions import repo_key

SUMMARY = "claim an area of a repo for a session: add, list, release, heartbeat"

DEFAULT_TTL_S = 1800
# A claim is advice that expires on its own. A day-long claim from one session
# would hide an area from every other for the whole day if it was forgotten.
MAX_TTL_S = 4 * 3600

# What a claim's area and session id, and a setup's name, may hold. These strings
# are printed into the start-up context of every later session in the repository,
# so a newline or a sentence of instructions must never get in: the class has no
# control character, quote, bracket or semicolon, and the length is capped.
NAME_RE = re.compile(r"[A-Za-z0-9 ._/:-]{1,80}")

MIGRATIONS = [(1, [
    "CREATE TABLE claims (id INTEGER PRIMARY KEY AUTOINCREMENT, repo TEXT NOT NULL, area TEXT NOT NULL, "
    "session TEXT NOT NULL, ttl INTEGER NOT NULL, created_at REAL NOT NULL, expires_at REAL NOT NULL)",
    "CREATE INDEX claims_repo ON claims (repo)",
])]

USAGE = """usage: fleet claim add --repo P --area TEXT --session ID [--ttl S] [--json]
       fleet claim list [--repo P] [--json]
       fleet claim release --id N
       fleet claim heartbeat --id N
"""


def valid_name(value):
    return isinstance(value, str) and NAME_RE.fullmatch(value) is not None and value.strip() != ""


def plain(text, limit=80):
    """One line of plain text for another session's context, whatever is stored.

    Rows written before the write-time check, or by another tool, may hold
    anything; every control, format and line-separator character becomes a
    space, runs of space collapse, and the result is cut at `limit`.
    """
    cleaned = "".join(" " if unicodedata.category(c)[0] in "CZ" else c for c in str(text))
    cleaned = " ".join(cleaned.split())
    return cleaned if len(cleaned) <= limit else cleaned[:limit - 3].rstrip() + "..."


def connect():
    conn = common.db()
    common.ensure_schema(conn, "claim", MIGRATIONS)
    return conn


def live_claims(conn, repo=None):
    """Unexpired claims, oldest first, optionally for one repository (a path)."""
    now = common.now()
    rows = conn.execute("SELECT * FROM claims WHERE expires_at > ? ORDER BY id", (now,)).fetchall()
    if repo is not None:
        key = repo_key(repo)
        rows = [r for r in rows if r["repo"] == key]
    return [{"id": r["id"], "repo": r["repo"], "area": r["area"], "session": r["session"],
             "created_at": int(r["created_at"]), "expires_at": int(r["expires_at"])} for r in rows]


def parse(argv, valued, flags=()):
    """{option: value} for --option VALUE pairs and bare flags; None on anything unknown."""
    options, i = {}, 0
    while i < len(argv):
        name = argv[i]
        if name in flags:
            options[name] = True
            i += 1
        elif name in valued and i + 1 < len(argv):
            options[name] = argv[i + 1]
            i += 2
        else:
            return None
    return options


def main(argv):
    if not argv or argv[0] not in ("add", "list", "release", "heartbeat"):
        sys.stderr.write(USAGE)
        return 2
    action = argv[0]
    options = parse(argv[1:], {"--repo", "--area", "--session", "--ttl", "--id"}, {"--json"})
    if options is None:
        sys.stderr.write(USAGE)
        return 2
    conn = connect()
    now = common.now()
    as_json = "--json" in options

    if action == "list":
        claims = live_claims(conn, options.get("--repo"))
        if as_json:
            common.emit({"claims": claims})
        for c in claims:
            if not as_json:
                print("%d  %s  %s  session %s  expires in %dm" % (
                    c["id"], plain(c["repo"], 200), plain(c["area"]), plain(c["session"], 40),
                    max(1, (c["expires_at"] - now) // 60)))
        return 0

    if action == "add":
        if not all(options.get(k) for k in ("--repo", "--area", "--session")):
            sys.stderr.write(USAGE)
            return 2
        for flag in ("--area", "--session"):
            if not valid_name(options[flag]):
                sys.stderr.write("fleet: %s takes 1 to 80 of letters, digits, space and . _ / : - only\n" % flag)
                return 2
        try:
            ttl = int(options.get("--ttl") or common.policy().get("claim_ttl_s", DEFAULT_TTL_S))
        except (TypeError, ValueError):
            sys.stderr.write("fleet: --ttl is a number of seconds\n")
            return 2
        if ttl < 1:
            sys.stderr.write("fleet: --ttl is a number of seconds, at least 1\n")
            return 2
        if ttl > MAX_TTL_S:
            sys.stderr.write("fleet: --ttl capped at %d seconds; a heartbeat extends a claim that is still needed\n" % MAX_TTL_S)
            ttl = MAX_TTL_S
        repo = repo_key(options["--repo"])
        for existing in live_claims(conn, repo):
            if existing["area"] == options["--area"]:
                result = dict(existing, added=False)
                if as_json:
                    common.emit(result)
                else:
                    print("already claimed: %d by session %s, expires in %dm" % (
                        existing["id"], plain(existing["session"], 40), max(1, (existing["expires_at"] - now) // 60)))
                return 0
        with conn:
            cursor = conn.execute(
                "INSERT INTO claims (repo, area, session, ttl, created_at, expires_at) VALUES (?, ?, ?, ?, ?, ?)",
                (repo, options["--area"], options["--session"], ttl, now, now + ttl))
        result = {"id": cursor.lastrowid, "repo": repo, "area": options["--area"],
                  "session": options["--session"], "created_at": int(now), "expires_at": int(now + ttl),
                  "added": True}
        if as_json:
            common.emit(result)
        else:
            print("claimed %d: %s in %s for %dm" % (result["id"], options["--area"], repo, ttl // 60))
        return 0

    try:
        claim_id = int(options.get("--id", ""))
    except ValueError:
        sys.stderr.write(USAGE)
        return 2
    with conn:
        if action == "release":
            changed = conn.execute("DELETE FROM claims WHERE id = ?", (claim_id,)).rowcount
        else:
            changed = conn.execute(
                "UPDATE claims SET expires_at = ? + ttl WHERE id = ? AND expires_at > ?",
                (now, claim_id, now)).rowcount
    if not changed:
        sys.stderr.write("fleet: no live claim %d\n" % claim_id)
        return 1
    return 0
