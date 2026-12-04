"""fleet hook: what the tool hooks call. Run through scripts/fleet-hook.sh, which
decides in shell whether this process is needed at all.

    fleet hook pre-bash       a command is about to run; refuse it once when a
                              live setup already provides what it starts
    fleet hook session-start  print up to three lines of what is going on in
                              this repository

Both read the tool's JSON payload on stdin and both fail open: whatever goes
wrong, the tool carries on as if there were no hook.
"""
import json
import os
import re
import shlex
import sys

from fleetlib import common
from fleetlib.cmd_claim import plain

SUMMARY = "tool-hook entry: pre-bash (refuse a duplicate start once) and session-start (what is going on here)"

# Commands that start a long-running thing. scripts/fleet-hook.sh matches the
# same strings as plain substrings (test/fleet/hook.sh keeps the two lists equal),
# and this module then checks that one of them really begins a command segment.
STARTERS = (
    "npm run dev", "npm start", "pnpm dev", "pnpm run dev", "pnpm start", "yarn dev", "yarn start",
    "bun run dev", "bun dev", "next dev", "xcrun simctl boot", "docker compose up", "docker-compose up",
)

MIGRATIONS = [(1, [
    # One row per refusal: the same session is told once per setup, then let through.
    "CREATE TABLE hook_refusals (session TEXT NOT NULL, setup TEXT NOT NULL, at REAL NOT NULL, "
    "PRIMARY KEY (session, setup))",
])]

SEGMENT_SPLIT = re.compile(r"&&|\|\||[;|\n]")
ENV_ASSIGNMENT = re.compile(r"^[A-Za-z_][A-Za-z0-9_]*=\S*$")


def payload():
    try:
        data = json.loads(sys.stdin.read() or "{}")
    except ValueError:
        return {}
    return data if isinstance(data, dict) else {}


def starts(command):
    """The command segments that begin with a starter, each as a list of words."""
    found = []
    for segment in SEGMENT_SPLIT.split(command):
        try:
            tokens = shlex.split(segment)
        except ValueError:
            tokens = segment.split()
        while tokens and ENV_ASSIGNMENT.match(tokens[0]):
            tokens = tokens[1:]
        text = " ".join(tokens)
        if any(text == s or text.startswith(s + " ") for s in STARTERS):
            found.append(tokens)
    return found


def mentions_port(tokens, port):
    for token in tokens:
        for part in re.split(r"[=:]", token):
            if part == str(port):
                return True
    return False


def provides(setup, tokens):
    """True when this setup is what the command would start, by name, port or the same command."""
    if setup["name"] in tokens:
        return True
    if setup["port"] and mentions_port(tokens, setup["port"]):
        return True
    return setup["cmd"] == tokens


def pre_bash():
    from fleetlib import cmd_up
    from fleetlib.cmd_sessions import repo_key

    data = payload()
    command = (data.get("tool_input") or {}).get("command") or ""
    segments = starts(command)
    if not segments or not os.path.exists(os.path.join(common.state_dir(), "ledger.db")):
        return 0
    cwd = data.get("cwd") or os.getcwd()
    here = repo_key(cwd)
    conn = cmd_up.connect()
    for setup in cmd_up.live_setups(conn):
        if setup["repo"] and setup["repo"] != here:
            continue
        if not any(provides(setup, tokens) for tokens in segments):
            continue
        session = str(data.get("session_id") or "")
        common.ensure_schema(conn, "hook", MIGRATIONS)
        with conn:
            fresh = conn.execute("INSERT OR IGNORE INTO hook_refusals VALUES (?, ?, ?)",
                                 (session, "%s|%s" % (setup["name"], setup["repo"] or ""), common.now())).rowcount
        if fresh:
            sys.stderr.write(
                "fleet: setup %s is already running (pid %d%s); `fleet setups` lists it. "
                "Run the command again if you still want a second one.\n" % (
                    plain(setup["name"], 40), setup["pid"], ", port %d" % setup["port"] if setup["port"] else ""))
            return 2
    return 0


def _minutes(epoch):
    return max(1, int((epoch - common.now()) // 60))


def ancestors():
    """Pids of this process's parents, nearest first (a few ps calls; only used when the payload names no session)."""
    found, pid = set(), os.getpid()
    for _ in range(8):
        status, out, _ = common.run(["/bin/ps", "-o", "ppid=", "-p", str(pid)], timeout=2)
        if status != 0 or not out.strip().isdigit() or int(out) <= 1:
            break
        pid = int(out)
        found.add(pid)
    return found


def session_start():
    from fleetlib import cmd_claim, cmd_sessions, cmd_up

    data = payload()
    cwd = data.get("cwd") or os.getcwd()
    here = cmd_sessions.repo_key(cwd)
    if not os.path.isdir(here):
        return 0
    me = data.get("session_id")
    lines = []

    rows, _ = cmd_sessions.collect(fast=True)
    # This session is in the registry too. Claude's payload names it; Codex's and agy's may not.
    mine = set() if me else ancestors()
    others = [r for r in rows if r["repo"] and cmd_sessions.repo_key(r["repo"]) == here
              and not (me and r.get("session_id") == me) and r.get("pid") not in mine]
    if others:
        names = ", ".join("%s%s" % (plain(r["tool"], 12), " " + plain(r["name"], 40) if r.get("name") else " pid %s" % plain(r["pid"], 12))
                          for r in others[:3])
        lines.append("fleet: %d other session%s active in this repo (%s); `fleet sessions` shows what each is doing."
                     % (len(others), "" if len(others) == 1 else "s", names))

    conn = cmd_up.connect()
    setups = [s for s in cmd_up.live_setups(conn) if not s["repo"] or s["repo"] == here]
    if setups:
        lines.append("fleet: running here: %s; reuse with `fleet up`, list with `fleet setups`." % ", ".join(
            "%s%s" % (plain(s["name"], 40), " (port %d)" % s["port"] if s["port"] else "") for s in setups[:4]))

    claims = cmd_claim.live_claims(cmd_claim.connect(), here)
    if claims:
        lines.append("fleet: claimed in this repo: %s." % "; ".join(
            "%s by session %s for %dm" % (plain(c["area"], 80), plain(c["session"], 40), _minutes(c["expires_at"]))
            for c in claims[:3]))

    # Names, areas and session ids were written by other sessions: plain() keeps
    # each to one line of ordinary text, and the whole output is three lines.
    if lines:
        print("\n".join(lines[:3]))
    return 0


def main(argv):
    if len(argv) != 1 or argv[0] not in ("pre-bash", "session-start"):
        sys.stderr.write("usage: fleet hook pre-bash|session-start   (JSON payload on stdin)\n")
        return 2
    try:
        return pre_bash() if argv[0] == "pre-bash" else session_start()
    except Exception as error:  # noqa: BLE001 - a hook must never break the tool it watches
        sys.stderr.write("fleet: hook skipped (%s)\n" % error)
        return 0
