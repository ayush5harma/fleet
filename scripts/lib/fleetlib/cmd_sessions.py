"""fleet sessions: every agent session on this Mac, from every tool.

Claude Code comes from `claude agents --json`, once per declared login, so a
background session (which has no process of its own) is listed too. Codex and
agy have no registry, so their processes and working directories are found the
way scripts/lib/agent-progress.py finds them. A session's plan comes from the
reduced state agent-progress already keeps in ~/.cache/system-config/
agent-progress/; this command reads that cache and never scans a transcript, so
a session whose plan nobody has drawn yet simply has no step.

Other commands import `collect`, `repo_info`, `repo_key` and `pid_alive` from here.
"""
import glob
import json
import os
import re
import struct
import sys
import zlib
from concurrent.futures import ThreadPoolExecutor

from fleetlib import common

SUMMARY = "every agent session on this Mac: tool, account, pid, cwd, repo, step, eta"

CLAUDE_TIMEOUT_S = 3
PRUNE_AFTER_S = 7 * 86400
CHECK_RE = re.compile(r"^\s*[-*]\s*\[([ xX/])\]\s*(.+?)\s*$")


# -- repository identity -----------------------------------------------------

_REPO_MEMO = {}


def repo_info(path):
    """(top, key) for a path: the git top level, and the main checkout's root.

    Worktrees of one repository are many top levels but one repository, and a
    claim or a finding made in one belongs to all of them, so the ledger keys
    on the main checkout. For an ordinary clone the two are the same. Both are
    None for a path that is not inside a git work tree.
    """
    if not path or not os.path.isdir(path):
        return None, None
    if path in _REPO_MEMO:
        return _REPO_MEMO[path]
    status, out, _ = common.run(
        ["git", "-C", path, "rev-parse", "--path-format=absolute", "--git-common-dir", "--show-toplevel"],
        timeout=3,
    )
    lines = out.splitlines()
    result = (None, None)
    if status == 0 and len(lines) >= 2:
        common_dir, top = lines[0], lines[1]
        key = os.path.dirname(common_dir) if os.path.basename(common_dir) == ".git" else top
        result = (os.path.realpath(top), os.path.realpath(key))
    _REPO_MEMO[path] = result
    return result


def repo_key(path):
    """The ledger's identity for a repository path; the real path when it is not one."""
    path = os.path.realpath(common.expand(path))
    return repo_info(path)[1] or path


# -- Claude Code -------------------------------------------------------------

def claude_bin():
    """The executable every Claude Code process here is started through.

    sc_claude_bin keeps a macOS privacy grant from being recorded against a
    version-named binary; it never fails and
    answers `claude` when the machinery is absent.
    """
    override = os.environ.get("FLEET_CLAUDE_BIN")
    if override:
        return override
    lib = os.path.join(os.path.dirname(os.path.abspath(__file__)), "..", "claude-bin.sh")
    if os.path.isfile(lib):
        status, out, _ = common.run(
            # Above sc_claude_bin's own 60 s, so that its bound and fallback
            # decide: the first call for a new version builds its bundle.
            ["/bin/bash", "-c", 'source "$1"; sc_claude_bin', "_", lib], timeout=65
        )
        out = out.strip()
        if status == 0 and out:
            return out
    return "claude"


def claude_logins():
    """[{name, config_dir, unset}]: how to reach each declared login.

    The extended login is reached by UNSETTING CLAUDE_CONFIG_DIR, never by
    setting it to the default path, which selects a different Keychain item.
    """
    home_default = os.path.realpath(common.expand("~/.claude"))
    logins = []
    for entry in common.accounts()["claude"]:
        name = entry.get("name")
        config = common.expand(entry.get("config_dir") or "")
        unset = name == "extended" or not config or os.path.realpath(config) == home_default
        logins.append({"name": name, "config_dir": config or home_default, "unset": unset})
    if not logins:
        logins.append({"name": None, "config_dir": home_default, "inherit": True, "unset": False})
    return logins


def _claude_row(raw, login):
    if not isinstance(raw, dict):
        return None
    pid = raw.get("pid")
    if isinstance(pid, int) and not pid_alive(pid):
        return None
    started = raw.get("startedAt")
    return {
        "tool": "claude",
        "account": login["name"],
        "pid": pid if isinstance(pid, int) else None,
        "cwd": raw.get("cwd") or "",
        "started_at": int(started / 1000) if isinstance(started, (int, float)) else None,
        "name": raw.get("name"),
        "session_id": raw.get("sessionId"),
        "kind": raw.get("kind"),
        "state": raw.get("status") or raw.get("state"),
        "_config_dir": login["config_dir"],
    }


def _claude_agents(binary, login):
    env = dict(os.environ)
    if not login.get("inherit"):
        if login["unset"]:
            env.pop("CLAUDE_CONFIG_DIR", None)
        else:
            env["CLAUDE_CONFIG_DIR"] = login["config_dir"]
    status, out, err = common.run([binary, "agents", "--json"], timeout=CLAUDE_TIMEOUT_S, env=env)
    label = login["name"] or "default"
    if status != 0:
        return [], "claude %s: %s" % (label, "timed out" if status == 124 else "no answer (status %d)" % status)
    try:
        listed = json.loads(out)
    except ValueError:
        return [], "claude %s: unreadable answer" % label
    if not isinstance(listed, list):
        return [], "claude %s: unreadable answer" % label
    rows = [_claude_row(raw, login) for raw in listed]
    return [r for r in rows if r], None


def claude_rows(errors):
    logins = claude_logins()
    binary = claude_bin()
    with ThreadPoolExecutor(max_workers=len(logins)) as pool:
        results = list(pool.map(lambda login: _claude_agents(binary, login), logins))
    rows = []
    for found, error in results:
        rows.extend(found)
        if error:
            errors.append(error)
    return rows


def claude_registry_rows():
    """Interactive Claude sessions straight from each login's own registry files.

    The SessionStart hook cannot afford a `claude agents` call (about 0.3 s a
    login, measured 2026-11-30), and a file read finds the same live sessions;
    only background sessions, which have no registry file here, are missed.
    """
    rows = []
    for login in claude_logins():
        for path in glob.glob(os.path.join(login["config_dir"], "sessions", "*.json")):
            raw = common.load_json(path)
            row = _claude_row(raw, login) if isinstance(raw, dict) else None
            if row and row["pid"]:
                row["kind"] = row["kind"] or "interactive"
                rows.append(row)
    return rows


# -- Codex and agy -----------------------------------------------------------

def pid_alive(pid):
    try:
        os.kill(int(pid), 0)
        return True
    except PermissionError:
        return True
    except (OSError, ValueError):
        return False


def parse_etime(text):
    """ps etime ([[dd-]hh:]mm:ss) to seconds."""
    days = 0
    if "-" in text:
        day, text = text.split("-", 1)
        days = int(day)
    parts = [int(x) for x in text.split(":")]
    while len(parts) < 3:
        parts.insert(0, 0)
    return days * 86400 + parts[0] * 3600 + parts[1] * 60 + parts[2]


def process_home(pid):
    """HOME of a process, read from its argument block; None when not readable.

    An agy profile is agy started with HOME set to the profile folder, so this
    is the only local signal of which profile a process belongs to. macOS hides
    the environment of some processes (measured 2026-11-30 from an agent shell:
    a plain `env -i HOME=x sleep` showed no environment through either ps -E or
    sysctl), so a caller must treat None as "unknown", not as the primary.
    """
    try:
        import ctypes
        import ctypes.util

        libc = ctypes.CDLL(ctypes.util.find_library("c"), use_errno=True)
        mib = (ctypes.c_int * 3)(1, 49, int(pid))
        size = ctypes.c_size_t(0)
        if libc.sysctl(mib, 3, None, ctypes.byref(size), None, 0) != 0 or not size.value:
            return None
        buf = ctypes.create_string_buffer(size.value)
        if libc.sysctl(mib, 3, buf, ctypes.byref(size), None, 0) != 0:
            return None
        raw = buf.raw[:size.value]
        argc = struct.unpack("i", raw[:4])[0]
        strings = raw[4:].split(b"\0")
        for item in strings[1:]:  # strings[0] is the executable path
            if item.startswith(b"HOME="):
                return item[5:].decode("utf-8", "replace")
    except Exception:  # noqa: BLE001 - an unreadable process is "unknown", never an error
        return None
    return None


def processes():
    """[{pid, name, age, cwd, home}] for codex and agy; same fixture shape as agent-progress."""
    fake = os.environ.get("AGENT_PROGRESS_PROCS")
    if fake:
        listed = common.load_json(fake, [])
        return listed if isinstance(listed, list) else []
    status, out, _ = common.run(["/bin/ps", "-axo", "pid=,etime=,args="], timeout=5)
    found = []
    for line in out.splitlines() if status == 0 else []:
        fields = line.split(None, 2)
        if len(fields) < 3:
            continue
        argv = fields[2].split()
        name = os.path.basename(argv[0]) if argv else ""
        if name not in ("codex", "agy"):
            continue
        # The Codex app-server daemon hosts threads for other clients and is
        # not a session of its own.
        if "app-server" in argv[1:3] or "pid-update-loop" in argv:
            continue
        try:
            found.append({"pid": int(fields[0]), "name": name, "age": parse_etime(fields[1])})
        except ValueError:
            continue
    if found:
        status, out, _ = common.run(
            ["/usr/sbin/lsof", "-a", "-d", "cwd", "-Fpn", "-p", ",".join(str(p["pid"]) for p in found)],
            timeout=5,
        )
        cwd, pid = {}, None
        for line in out.splitlines() if status == 0 else []:
            if line.startswith("p"):
                pid = int(line[1:])
            elif line.startswith("n") and pid:
                cwd[pid] = line[1:]
        for proc in found:
            proc["cwd"] = cwd.get(proc["pid"], "")
    return found


def agy_account(proc):
    declared = common.accounts()["agy"]
    home = proc.get("home") if "home" in proc else (process_home(proc["pid"]) if proc.get("name") == "agy" else None)
    if home:
        home = os.path.realpath(common.expand(home))
        for entry in declared:
            if entry.get("home") and os.path.realpath(common.expand(entry["home"])) == home:
                return entry.get("name")
        if home == os.path.realpath(common.expand("~")):
            for entry in declared:
                if not entry.get("home"):
                    return entry.get("name")
        return None
    return declared[0].get("name") if len(declared) == 1 else None


def codex_account():
    declared = common.accounts()["codex"]
    return (declared[0].get("name") if declared else None) or "default"


def process_rows(now):
    rows = []
    for proc in processes():
        name = proc.get("name")
        if name not in ("codex", "agy"):
            continue
        rows.append({
            "tool": name,
            "account": codex_account() if name == "codex" else agy_account(proc),
            "pid": proc.get("pid"),
            "cwd": proc.get("cwd") or "",
            "started_at": int(now - proc.get("age", 0)),
            "name": None,
            "session_id": None,
            "kind": "interactive",
            "state": None,
        })
    return rows


# -- plans from agent-progress's cache --------------------------------------

def progress_cache():
    return os.environ.get("AGENT_PROGRESS_CACHE") or common.expand("~/.cache/system-config/agent-progress")


def cache_state(kind, path):
    """The reduced state agent-progress cached for a transcript, or None.

    The file name must match agent-progress._cache_path exactly: crc32 of the
    path, then the transcript's own name.
    """
    raw = path.encode("utf-8", "replace")
    key = "%08x-%s" % (zlib.crc32(raw), re.sub(r"[^A-Za-z0-9._-]", "_", os.path.basename(path))[-80:])
    saved = common.load_json(os.path.join(progress_cache(), kind, key + ".json"))
    state = saved.get("s") if isinstance(saved, dict) else None
    return state if isinstance(state, dict) else None


def plan_of(items, updated):
    """items: [(label, status)] to {done, total, title, updated}; None for no steps."""
    if not items:
        return None
    done = sum(1 for _, status in items if status == "completed")
    current = next((label for label, status in items if status == "in_progress"), "")
    following = next((label for label, status in items if status == "pending"), "")
    return {"done": done, "total": len(items), "title": " ".join((current or following).split()),
            "updated": updated or 0.0}


def claude_plan(state):
    if state.get("kind") == "todo":
        items = [(t.get("a") if t.get("s") == "in_progress" and t.get("a") else t.get("c", ""), t.get("s"))
                 for t in state.get("todos", [])]
    elif state.get("kind") == "tasks":
        items = []
        for key in state.get("order", []):
            task = state.get("tasks", {}).get(key)
            if task:
                items.append((task.get("a") if task.get("s") == "in_progress" and task.get("a") else task.get("c", ""),
                              task.get("s")))
    else:
        return None
    return plan_of(items, state.get("ts"))


def codex_rollouts(max_age_s, now):
    home = os.environ.get("CODEX_HOME") or common.expand("~/.codex")
    found = []
    for path in glob.glob(os.path.join(home, "sessions", "*", "*", "*", "rollout-*.jsonl")):
        try:
            mtime = os.stat(path).st_mtime
        except OSError:
            continue
        if now - mtime <= max_age_s:
            found.append((mtime, path))
    return sorted(found, reverse=True)


def agy_task_plan(brain):
    path = os.path.join(brain, "task.md")
    try:
        with open(path, encoding="utf-8", errors="replace") as handle:
            text = handle.read(262144)
        mtime = os.stat(path).st_mtime
    except OSError:
        return None
    items = []
    for line in text.splitlines():
        match = CHECK_RE.match(line)
        if match:
            mark = match.group(1)
            items.append((match.group(2), "completed" if mark in "xX" else "in_progress" if mark == "/" else "pending"))
    return plan_of(items, mtime)


def attach_plans(rows, now):
    """Fill `plan` (done, total, title, updated) and `plan_key` from the cache, or leave them None."""
    for row in rows:
        row["plan"], row["plan_key"] = None, None

    for row in rows:
        if row["tool"] != "claude" or not row.get("session_id"):
            continue
        matches = glob.glob(os.path.join(row["_config_dir"], "projects", "*", row["session_id"] + ".jsonl"))
        if not matches:
            continue
        state = cache_state("claude", max(matches, key=os.path.getmtime))
        if state:
            row["plan"], row["plan_key"] = claude_plan(state), "claude:" + row["session_id"]

    codex = sorted((r for r in rows if r["tool"] == "codex"), key=lambda r: -(r["started_at"] or 0))
    if codex:
        states = []
        for mtime, path in codex_rollouts(12 * 3600, now):
            state = cache_state("codex", path)
            if state and state.get("id") and not state.get("parent"):
                states.append((mtime, state))
        used = set()
        for row in codex:
            for mtime, state in states:
                if state["id"] in used or state.get("cwd") != row["cwd"] or mtime < (row["started_at"] or 0) - 60:
                    continue
                used.add(state["id"])
                plan = state.get("plan")
                if plan:
                    row["plan"] = plan_of([(s.get("c", ""), s.get("s")) for s in plan], state.get("pts"))
                    row["plan_key"] = "codex:" + state["id"]
                break

    agy = sorted((r for r in rows if r["tool"] == "agy"), key=lambda r: -(r["started_at"] or 0))
    if agy:
        summaries = []
        for path in glob.glob(os.path.join(progress_cache(), "agy", "*.json")):
            summary = common.load_json(path)
            if isinstance(summary, dict):
                summaries.append(summary)
        summaries.sort(key=lambda s: -float(s.get("ts") or 0))
        used = set()
        for row in agy:
            for summary in summaries:
                if summary.get("conv") in used or float(summary.get("ts") or 0) < (row["started_at"] or 0):
                    continue
                if row["cwd"] and summary.get("cwd") and summary["cwd"] != row["cwd"]:
                    continue
                used.add(summary.get("conv"))
                if summary.get("brain"):
                    row["plan"] = agy_task_plan(summary["brain"])
                    row["plan_key"] = "agy:" + str(summary.get("conv"))
                break


# -- eta ---------------------------------------------------------------------

MIGRATIONS = [(1, [
    # One mark per (session, steps done): when this command first saw that many
    # steps finished. Step times are the gaps between marks, because the plan
    # the tools keep records which steps are done but not when each was.
    "CREATE TABLE progress_marks (session_key TEXT NOT NULL, done INTEGER NOT NULL, at REAL NOT NULL, "
    "PRIMARY KEY (session_key, done))",
])]


def median(values):
    ordered = sorted(values)
    middle = len(ordered) // 2
    return ordered[middle] if len(ordered) % 2 else (ordered[middle - 1] + ordered[middle]) / 2.0


def step_seconds(marks):
    """Per-step durations from [(done, at)] marks in ascending done order."""
    steps = []
    for (done_a, at_a), (done_b, at_b) in zip(marks, marks[1:]):
        count = done_b - done_a
        if count > 0 and at_b > at_a:
            steps.extend([(at_b - at_a) / count] * count)
    return steps


def annotate(conn, rows, now):
    """Set `step` and `eta` on every row, recording this sighting of its progress."""
    common.ensure_schema(conn, "sessions", MIGRATIONS)
    with conn:
        conn.execute("DELETE FROM progress_marks WHERE at < ?", (now - PRUNE_AFTER_S,))
        for row in rows:
            plan, key = row.pop("plan"), row.pop("plan_key")
            row["step"], row["eta"] = None, None
            if not plan or not key:
                continue
            row["step"] = ("%d/%d %s" % (plan["done"], plan["total"], plan["title"])).strip() if plan["title"] \
                else "%d/%d%s" % (plan["done"], plan["total"], " done" if plan["done"] >= plan["total"] else "")
            seen = conn.execute("SELECT MAX(done) FROM progress_marks WHERE session_key = ?", (key,)).fetchone()[0]
            restarted = seen is not None and plan["done"] < seen
            if restarted:
                # The plan was replaced, so earlier steps say nothing about the new one.
                conn.execute("DELETE FROM progress_marks WHERE session_key = ?", (key,))
            if seen is None or restarted:
                start = plan["updated"] if restarted else row["started_at"]
                conn.execute("INSERT OR IGNORE INTO progress_marks VALUES (?, 0, ?)",
                             (key, start or plan["updated"] or now))
            last = conn.execute("SELECT MAX(at) FROM progress_marks WHERE session_key = ?", (key,)).fetchone()[0]
            when = min(max(plan["updated"] or now, last), now)
            if plan["done"] > 0:
                conn.execute("INSERT OR IGNORE INTO progress_marks VALUES (?, ?, ?)", (key, plan["done"], when))
            marks = [(r[0], r[1]) for r in conn.execute(
                "SELECT done, at FROM progress_marks WHERE session_key = ? ORDER BY done", (key,))]
            steps = step_seconds(marks)
            remaining = plan["total"] - plan["done"]
            if steps and remaining > 0:
                row["eta"] = int(now + remaining * median(steps))


# -- the command -------------------------------------------------------------

def collect(fast=False):
    """(rows, errors). `fast` swaps the `claude agents` calls for registry reads."""
    now = common.now()
    errors = []
    rows = claude_registry_rows() if fast else claude_rows(errors)
    rows += process_rows(now)
    for row in rows:
        row["repo"] = repo_info(row["cwd"])[0]
    return rows, errors


def _public(row):
    return {k: v for k, v in row.items() if not k.startswith("_")}


def _age(seconds):
    seconds = max(0, int(seconds))
    if seconds >= 3600:
        return "%dh%02dm" % (seconds // 3600, seconds % 3600 // 60)
    return "%dm" % max(1, seconds // 60)


def main(argv):
    if any(a not in ("--json",) for a in argv):
        sys.stderr.write("usage: fleet sessions [--json]\n")
        return 2
    now = common.now()
    rows, errors = collect()
    attach_plans(rows, now)
    try:
        conn = common.db()
        annotate(conn, rows, now)
    except Exception as error:  # noqa: BLE001 - a ledger problem costs the eta, not the listing
        sys.stderr.write("fleet: no eta (%s)\n" % error)
        for row in rows:
            row.pop("plan", None), row.pop("plan_key", None)
            row.setdefault("step", None), row.setdefault("eta", None)
    rows.sort(key=lambda r: (r["tool"], r["started_at"] or 0))
    if "--json" in argv:
        common.emit({"sessions": [_public(r) for r in rows], "errors": errors})
        return 0
    home = os.path.expanduser("~")
    for row in rows:
        cwd = row["repo"] or row["cwd"] or "?"
        cwd = "~" + cwd[len(home):] if cwd.startswith(home) else cwd
        parts = ["%-6s" % row["tool"], "%-9s" % (row["account"] or "-"), "pid %-6s" % (row["pid"] or "-"), cwd]
        if row["step"]:
            parts.append(row["step"])
        if row["eta"]:
            parts.append("eta %s" % _age(row["eta"] - now))
        print("  ".join(parts))
    for error in errors:
        sys.stderr.write("fleet: %s\n" % error)
    return 0
