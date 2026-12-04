"""fleet finding: what one session learned, in a form another can use.

A finding is a short result and the path of the full note. It is keyed by
repository, commit and question, and a later add for the same key replaces the
earlier one. The 1,200 character cap is the point: results cross between
sessions, transcripts do not.
"""
import os
import re
import sys

from fleetlib import common
from fleetlib.cmd_claim import parse
from fleetlib.cmd_sessions import repo_key

SUMMARY = "record or list findings: a short result and the path of the full note"

SUMMARY_LIMIT = 1200

MIGRATIONS = [(1, [
    "CREATE TABLE findings (id INTEGER PRIMARY KEY AUTOINCREMENT, repo TEXT NOT NULL, commit_sha TEXT NOT NULL, "
    "question TEXT NOT NULL, summary TEXT NOT NULL, path TEXT NOT NULL, created_at REAL NOT NULL, "
    "UNIQUE (repo, commit_sha, question))",
    "CREATE INDEX findings_created ON findings (created_at)",
])]

USAGE = """usage: fleet finding add --repo P [--commit SHA] --question TEXT --summary TEXT --path FILE
       fleet finding list --json [--since EPOCH]
"""

STOP_WORDS = frozenset(
    "a an and are as at be by do does for from how i if in is it its of on or that the this to was we what when "
    "where which who why with you your".split())


def connect():
    conn = common.db()
    common.ensure_schema(conn, "finding", MIGRATIONS)
    return conn


def words(text):
    """Lower-case content words with plural and -ing/-ed endings trimmed, as a set."""
    found = set()
    for word in re.findall(r"[a-z0-9]+", text.lower()):
        if word in STOP_WORDS or len(word) < 2:
            continue
        for ending in ("ing", "ed", "es", "s"):
            if word.endswith(ending) and len(word) - len(ending) >= 3:
                word = word[:-len(ending)]
                break
        found.add(word)
    return found


def head_commit(repo):
    """The repository's current HEAD, or '' when it is not a git work tree."""
    status, out, _ = common.run(["git", "-C", repo, "rev-parse", "HEAD"], timeout=3)
    return out.strip() if status == 0 else ""


def view(row):
    return {"id": row["id"], "repo": row["repo"], "commit": row["commit_sha"] or None,
            "question": row["question"], "summary": row["summary"], "path": row["path"],
            "created_at": int(row["created_at"])}


def add(options):
    missing = [k for k in ("--repo", "--question", "--summary", "--path") if not options.get(k)]
    if missing:
        sys.stderr.write(USAGE)
        return 2
    summary = options["--summary"]
    if len(summary) > SUMMARY_LIMIT:
        sys.stderr.write(
            "fleet: the summary is %d characters, over the %d limit. Results cross between sessions, not "
            "transcripts: keep the result short and put the rest in the note at --path.\n" % (len(summary), SUMMARY_LIMIT))
        return 2
    repo = repo_key(options["--repo"])
    path = os.path.abspath(common.expand(options["--path"]))
    here = os.path.realpath(common.expand(options["--repo"]))
    if not os.path.exists(path):
        sys.stderr.write("fleet: note %s does not exist yet; recorded anyway\n" % path)
    # HEAD of the path given, which in a worktree is that worktree's, not the main checkout's.
    commit = options.get("--commit") or head_commit(here)
    conn = connect()
    with conn:
        conn.execute(
            "INSERT INTO findings (repo, commit_sha, question, summary, path, created_at) VALUES (?, ?, ?, ?, ?, ?) "
            "ON CONFLICT (repo, commit_sha, question) DO UPDATE SET summary = excluded.summary, "
            "path = excluded.path, created_at = excluded.created_at",
            (repo, commit, options["--question"], summary, path, common.now()))
    row = conn.execute("SELECT * FROM findings WHERE repo = ? AND commit_sha = ? AND question = ?",
                       (repo, commit, options["--question"])).fetchone()
    if "--json" in options:
        common.emit(view(row))
    else:
        print("recorded finding %d for %s" % (row["id"], repo))
    return 0


def all_findings(conn, since=0.0):
    rows = conn.execute("SELECT * FROM findings WHERE created_at >= ? ORDER BY created_at DESC, id DESC",
                        (since,)).fetchall()
    return [view(r) for r in rows]


def main(argv):
    if not argv or argv[0] not in ("add", "list"):
        sys.stderr.write(USAGE)
        return 2
    options = parse(argv[1:], {"--repo", "--commit", "--question", "--summary", "--path", "--since"}, {"--json"})
    if options is None:
        sys.stderr.write(USAGE)
        return 2
    if argv[0] == "add":
        return add(options)
    try:
        since = float(options.get("--since") or 0)
    except ValueError:
        sys.stderr.write("fleet: --since is epoch seconds\n")
        return 2
    findings = all_findings(connect(), since)
    if "--json" in options:
        common.emit({"findings": findings})
    else:
        for f in findings:
            print("%d  %s  %s  %s" % (f["id"], f["repo"], f["question"], f["path"]))
    return 0
