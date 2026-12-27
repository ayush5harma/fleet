#!/usr/bin/env python3
"""Plan progress and running subagents for Claude Code, Codex and agy sessions.

The owner asked (2026-09-27) to see, in every agent CLI, which model is
working and how much of the task is done, and to see the agents working under
the chat. Each CLI records the agent's own plan somewhere different, so this
one module reads all three and renders the same bar everywhere:

  Claude Code  the session transcript JSONL (the status line's
               `transcript_path`): the latest TodoWrite snapshot, or the
               TaskCreate/TaskUpdate event stream (the newer task tools; a
               created task's id is only in its tool_result, "Task #N created
               successfully", the same thing Claude Code's own reducer
               parses). Subagents are <transcript>/subagents/agent-<id>.jsonl
               with a .meta.json beside each (agentType, description,
               toolUseId, model, spawnDepth, parentAgentId: measured on
               2.1.283), plus any Agent/Task tool_use with no result yet.
  Codex        the rollout JSONL under ~/.codex/sessions/YYYY/MM/DD/:
               update_plan function calls (or a persisted plan_update event),
               the model from turn_context, tokens from token_count, and a
               sub-agent is another rollout whose session_meta names this one
               as parent_thread_id (measured on 0.155.1 and 0.157.1).
  agy          <appDataDir>/brain/<conversation-id>/task.md, the checkbox list
               agy's planning mode keeps (`[ ]`, `[/]` in progress, `[x]`;
               from the prompt template in the 1.2.11 binary), and the status
               line payload for the model and subagents.

Budget: the Claude status line calls this on every refresh, so a transcript is
never re-parsed. Each file is scanned INCREMENTALLY: the reduced state and the
byte offset it covers live in ~/.cache/system-config/agent-progress/, and a
refresh reads only the bytes appended since. The first scan is a C-speed
substring filter over the lines; only lines that can matter are JSON-parsed.

Usage (the shell wrappers are claude-statusline, agy-statusline and
agent-board):
  agent-progress.py claude-lines --transcript PATH [--plain]
  agent-progress.py claude-subagent-rows            (stdin: subagentStatusLine)
  agent-progress.py agy-lines [--with-model] [--plain]   (stdin: agy payload)
  agent-progress.py board [--once] [--interval S] [--json] [--plain]
  agent-progress.py json claude|codex|agy PATH      (debugging and tests)

Python 3.9 compatible (/usr/bin/python3 on macOS).
"""

import calendar
import glob
import json
import os
import re
import sys
import time
import zlib

VERSION = 2
HOME = os.path.expanduser("~")
CACHE = os.environ.get("AGENT_PROGRESS_CACHE") or os.path.join(
    HOME, ".cache", "system-config", "agent-progress")
# A subagent whose transcript has not grown for this long is not shown: a
# process that exited mid-run leaves no completion marker at all (Claude Code
# says so itself in its "stopped" notification), so silence is the only tell.
STALE_S = int(os.environ.get("AGENT_PROGRESS_STALE_S", "900"))
# A plan that finished this long ago is history, not progress.
DONE_HIDE_S = int(os.environ.get("AGENT_PROGRESS_DONE_HIDE_S", "900"))
MAX_AGENTS = int(os.environ.get("AGENT_PROGRESS_MAX_AGENTS", "4"))
TAIL_BYTES = 65536

PLAIN = bool(os.environ.get("NO_COLOR"))
DIM, BOLD, RST, CYAN, GREEN, YELLOW, MAG = (
    "\033[2m", "\033[1m", "\033[0m", "\033[36m", "\033[32m", "\033[33m", "\033[35m")


def c(code, text):
    return text if PLAIN else code + text + RST


def now():
    v = os.environ.get("AGENT_PROGRESS_NOW")
    return float(v) if v else time.time()


def iso_epoch(s):
    """ISO-8601 (2026-09-26T08:48:48.594Z) to epoch seconds; 0 when absent."""
    if not s or not isinstance(s, str):
        return 0.0
    m = re.match(r"(\d{4})-(\d\d)-(\d\d)T(\d\d):(\d\d):(\d\d)(\.\d+)?", s)
    if not m:
        return 0.0
    y, mo, d, h, mi, se = (int(x) for x in m.groups()[:6])
    frac = float(m.group(7) or 0)
    return calendar.timegm((y, mo, d, h, mi, se, 0, 0, 0)) + frac


TS_RE = re.compile(rb'"timestamp":"([^"]+)"')


def line_ts(line):
    m = TS_RE.search(line)
    return iso_epoch(m.group(1).decode("ascii", "replace")) if m else 0.0


def loads(line):
    try:
        return json.loads(line)
    except (ValueError, UnicodeDecodeError):
        return None


# ── the incremental scanner ────────────────────────────────────────────────

def _cache_path(kind, path):
    # crc32 rather than hashlib: importing _hashlib loads OpenSSL, 11 ms of a
    # refresh measured 2026-09-27; the readable tail keeps collisions moot.
    raw = path.encode("utf-8", "replace")
    key = "%08x-%s" % (zlib.crc32(raw), re.sub(r"[^A-Za-z0-9._-]", "_", os.path.basename(path))[-80:])
    return os.path.join(CACHE, kind, key + ".json")


PRUNE_DAYS = int(os.environ.get("AGENT_PROGRESS_PRUNE_DAYS", "14"))


def _prune():
    """Once a day, drop cache files untouched for PRUNE_DAYS: they hold todo
    text, agent descriptions and titles, and must not outlive the
    transcripts Claude Code itself deletes (cleanupPeriodDays)."""
    stamp = os.path.join(CACHE, ".pruned")
    try:
        if now() - os.stat(stamp).st_mtime < 86400:
            return
    except OSError:
        pass
    try:
        os.makedirs(CACHE, mode=0o700, exist_ok=True)
        os.chmod(CACHE, 0o700)
        with open(stamp, "w"):
            pass
        cutoff = now() - PRUNE_DAYS * 86400
        for p in glob.glob(os.path.join(CACHE, "*", "*.json")):
            if os.stat(p).st_mtime < cutoff:
                os.unlink(p)
    except OSError:
        pass


def _save(cpath, state):
    _prune()
    try:
        os.makedirs(os.path.dirname(cpath), mode=0o700, exist_ok=True)
        tmp = cpath + ".%d.tmp" % os.getpid()
        fd = os.open(tmp, os.O_WRONLY | os.O_CREAT | os.O_TRUNC, 0o600)
        with os.fdopen(fd, "w") as f:
            json.dump(state, f, separators=(",", ":"))
        os.replace(tmp, cpath)
    except OSError:
        pass


def scan(kind, path, init, feed):
    """Reduce every complete line of `path` through feed(state, line).

    The reduced state is cached with the byte offset it covers, so a refresh
    reads only what was appended; a file that shrank or was replaced (a new
    inode) is scanned from the start again."""
    try:
        st = os.stat(path)
    except OSError:
        return None
    cpath = _cache_path(kind, path)
    saved = None
    try:
        with open(cpath) as f:
            saved = json.load(f)
    except (OSError, ValueError):
        saved = None
    try:
        f = open(path, "rb")
    except OSError:
        return None
    with f:
        # The first bytes are the file's fingerprint: a file rewritten in
        # place (same inode, as `cp` onto it does) no longer matches them.
        head = f.read(4096)
        fresh = init()
        # A cached state missing any key the reducer now keeps (a reducer
        # changed without a VERSION bump) is rebuilt, not fed into a KeyError
        # on every refresh.
        if (not isinstance(saved, dict) or saved.get("v") != VERSION
                or not isinstance(saved.get("s"), dict) or set(fresh) - set(saved["s"])
                or saved.get("ino") != st.st_ino or saved.get("off", 0) > st.st_size
                or saved.get("head") != zlib.crc32(head[:saved.get("hlen", 0)])):
            saved = {"v": VERSION, "ino": st.st_ino, "off": 0, "hlen": 0, "head": 0, "s": fresh}
        off = saved["off"]
        if off < st.st_size:
            try:
                f.seek(off)
                data = f.read(st.st_size - off)
            except OSError:
                return saved["s"]
            end = data.rfind(b"\n")
            if end >= 0:
                s = saved["s"]
                for line in data[:end].split(b"\n"):
                    if not line:
                        continue
                    # One malformed line (a tool input of an unexpected
                    # shape) is skipped: raising here would leave the offset
                    # where it was, so every refresh re-read the same bytes
                    # and died on the same line (PR review, 2026-09-27).
                    try:
                        feed(s, line)
                    except Exception:  # noqa: BLE001 - any bad line, never the scan
                        continue
                saved["off"] = off + end + 1
                saved["hlen"] = min(len(head), saved["off"])
                saved["head"] = zlib.crc32(head[:saved["hlen"]])
                _save(cpath, saved)
    return saved["s"]


def tail(path, n=TAIL_BYTES):
    try:
        with open(path, "rb") as f:
            f.seek(0, 2)
            size = f.tell()
            f.seek(max(0, size - n))
            data = f.read()
    except OSError:
        return b""
    if size > n:
        data = data[data.find(b"\n") + 1:]
    return data


# ── plans and bars ─────────────────────────────────────────────────────────

def plan_summary(items, updated=0.0):
    """items: [(label, status)] with status pending|in_progress|completed."""
    if not items:
        return None
    total = len(items)
    done = sum(1 for _, st in items if st == "completed")
    current, nxt = "", ""
    for label, st in items:
        if st == "in_progress" and not current:
            current = label
        if st == "pending" and not nxt:
            nxt = label
    return {"done": done, "total": total, "current": current, "next": nxt,
            "updated": updated}


def bar(done, total):
    cells = max(1, min(total, 10))
    filled = done * cells // total if total else 0
    return "▓" * filled + "░" * (cells - filled)


def short(text, n=48):
    text = " ".join(str(text).split())
    return text if len(text) <= n else text[:n - 1] + "…"


def plan_text(p, n=48):
    """'▓▓▓▓░░ 4/6 Writing tests' -- or '' for no plan or a finished old one."""
    if not p or not p.get("total"):
        return ""
    finished = p["done"] >= p["total"]
    if finished and p.get("updated") and now() - p["updated"] > DONE_HIDE_S:
        return ""
    s = c(GREEN if finished else CYAN, bar(p["done"], p["total"])) + " %d/%d" % (p["done"], p["total"])
    if finished:
        return s + c(DIM, " done")
    if p.get("current"):
        return s + " " + short(p["current"], n)
    if p.get("next"):
        return s + c(DIM, " next: ") + short(p["next"], n)
    return s


def pretty_model(mid):
    """A Claude id or alias as a person says it: claude-<family>-5-5 -> <Family> 5.5, <family> -> <Family>."""
    if not mid:
        return ""
    mid = str(mid)
    m = re.match(r"(?:claude-)?(opus|sonnet|haiku|fable)(?:-(\d+))?(?:-(\d{1,2}))?(?:\b|$)", mid)
    if m:
        name = m.group(1).capitalize()
        if m.group(2):
            name += " " + m.group(2) + ("." + m.group(3) if m.group(3) else "")
        return name
    if mid == "inherit":
        return "inherit"
    return mid


def dur(seconds):
    s = max(0, int(seconds))
    if s < 60:
        return "%ds" % s
    if s < 3600:
        return "%dm%02ds" % (s // 60, s % 60)
    return "%dh%02dm" % (s // 3600, (s % 3600) // 60)


def ktok(n):
    n = int(n or 0)
    if n >= 1000000:
        return "%.1fM" % (n / 1e6)
    if n >= 1000:
        return "%dk" % (n // 1000)
    return str(n)


# ── Claude Code ────────────────────────────────────────────────────────────

CL_TOOL_MARKERS = (b'"TodoWrite"', b'"TaskCreate"', b'"TaskUpdate"',
                   b'"name":"Agent"', b'"name":"Task"')
TU_ID_RE = re.compile(rb'"tool_use_id":"([^"]+)"')
CREATED_RE = re.compile(r"Task #(\S+?) created successfully")
AGENT_ID_RE = re.compile(r"agentId: ([A-Za-z0-9]+)")
NOTE_TASK_RE = re.compile(rb"<task-id>([^<]+)</task-id>")
NOTE_TU_RE = re.compile(rb"<tool-use-id>([^<]+)</tool-use-id>")
NOTE_STATUS_RE = re.compile(rb"<status>(completed|failed|killed|stopped)</status>")
MODEL_RE = re.compile(rb'"model":"((?:claude-)?[a-z]+[-a-z0-9.\[\]]*)"')
# A subagent's own model: the last claude-* id in its transcript's tail (a
# tool input such as an Agent spawn's "model":"sonnet" must not win).
TAIL_MODEL_RE = re.compile(rb'"model":"(claude-[-a-z0-9.\[\]]+)"')
USAGE_RE = {k: re.compile(rb'"' + k.encode() + rb'":(\d+)')
            for k in ("input_tokens", "cache_creation_input_tokens", "cache_read_input_tokens")}


def claude_init():
    return {"kind": "", "todos": [], "tasks": {}, "order": [], "pc": {}, "pa": {},
            "fin": {}, "done_tu": {}, "ts": 0.0, "model": "", "ctx": 0}


def _texts(content):
    if isinstance(content, str):
        return content
    if isinstance(content, list):
        return "\n".join(x.get("text", "") for x in content if isinstance(x, dict))
    return ""


def _mark(d, key, ts, cap=500):
    """Record when `key` finished; keep the newest `cap` marks."""
    d[key] = max(ts, d.get(key, 0.0))
    if len(d) > cap:
        for k in sorted(d, key=d.get)[:len(d) - cap]:
            del d[k]


def claude_feed(s, line):
    if b'"tool_use"' in line and any(m in line for m in CL_TOOL_MARKERS):
        obj = loads(line)
        content = ((obj or {}).get("message") or {}).get("content")
        if isinstance(content, list):
            ts = iso_epoch(obj.get("timestamp"))
            for b in content:
                if not isinstance(b, dict) or b.get("type") != "tool_use":
                    continue
                name, inp, tid = b.get("name"), b.get("input") or {}, b.get("id") or ""
                if name == "TodoWrite" and isinstance(inp.get("todos"), list):
                    s["kind"], s["ts"] = "todo", ts
                    s["todos"] = [{"c": str(t.get("content", "")), "a": str(t.get("activeForm") or ""),
                                   "s": str(t.get("status", "pending"))}
                                  for t in inp["todos"] if isinstance(t, dict)]
                elif name == "TaskCreate":
                    s["kind"], s["ts"] = "tasks", ts
                    s["pc"][tid] = {"c": str(inp.get("subject", "")), "a": str(inp.get("activeForm") or "")}
                elif name == "TaskUpdate" and inp.get("taskId") is not None:
                    s["kind"], s["ts"] = "tasks", ts
                    k = str(inp["taskId"])
                    if inp.get("status") == "deleted":
                        s["tasks"].pop(k, None)
                        if k in s["order"]:
                            s["order"].remove(k)
                        continue
                    t = s["tasks"].setdefault(k, {"c": "", "a": "", "s": "pending"})
                    if k not in s["order"]:
                        s["order"].append(k)
                    if inp.get("status") in ("pending", "in_progress", "completed"):
                        t["s"] = inp["status"]
                    if inp.get("subject"):
                        t["c"] = str(inp["subject"])
                    if inp.get("activeForm"):
                        t["a"] = str(inp["activeForm"])
                elif name in ("Agent", "Task") and ("prompt" in inp or "subagent_type" in inp):
                    s["pa"][tid] = {"d": str(inp.get("description", "")), "t": str(inp.get("subagent_type") or "general-purpose"),
                                    "m": str(inp.get("model") or ""), "ts": ts}
    if (s["pc"] or s["pa"]) and b'"tool_result"' in line:
        ids = [x.decode("ascii", "replace") for x in TU_ID_RE.findall(line)]
        if any(i in s["pc"] or i in s["pa"] for i in ids):
            obj = loads(line)
            content = ((obj or {}).get("message") or {}).get("content")
            for b in content if isinstance(content, list) else []:
                if not isinstance(b, dict) or b.get("type") != "tool_result":
                    continue
                tid, text = b.get("tool_use_id"), _texts(b.get("content"))
                if tid in s["pc"]:
                    pend = s["pc"].pop(tid)
                    m = CREATED_RE.search(text)
                    if m:
                        k = m.group(1)
                        s["tasks"][k] = {"c": pend["c"], "a": pend["a"], "s": "pending"}
                        if k not in s["order"]:
                            s["order"].append(k)
                if tid in s["pa"]:
                    m = AGENT_ID_RE.search(text)
                    if "Async agent launched" in text and m:
                        s["pa"][tid]["async"] = m.group(1)
                    else:
                        s["pa"].pop(tid, None)
                        _mark(s["done_tu"], tid, line_ts(line) or now())
    if b"<task-notification>" in line and NOTE_STATUS_RE.search(line):
        # WHEN it finished, not only that it did: an agent resumed with
        # SendMessage writes to the same transcript after this, and must
        # show as running again (PR review, 2026-09-27).
        ts = line_ts(line) or now()
        for m in NOTE_TASK_RE.findall(line):
            _mark(s["fin"], m.decode("ascii", "replace"), ts)
        for m in NOTE_TU_RE.findall(line):
            tu = m.decode("ascii", "replace")
            s["pa"].pop(tu, None)
            _mark(s["done_tu"], tu, ts)
        for k in [k for k, v in s["pa"].items() if v.get("async") in s["fin"]]:
            s["pa"].pop(k, None)
    if b'"usage"' in line and b'"assistant"' in line:
        m = MODEL_RE.search(line)
        if m:
            s["model"] = m.group(1).decode("ascii", "replace")
        ctx = 0
        for r in USAGE_RE.values():
            u = r.search(line)
            ctx += int(u.group(1)) if u else 0
        if ctx:
            s["ctx"] = ctx


def claude_state(path):
    return scan("claude", path, claude_init, claude_feed)


def claude_plan(s):
    if not s:
        return None
    if s["kind"] == "todo":
        items = [(t["a"] if t["s"] == "in_progress" and t["a"] else t["c"], t["s"]) for t in s["todos"]]
    elif s["kind"] == "tasks":
        items = []
        for k in s["order"]:
            t = s["tasks"].get(k)
            if t:
                items.append((t["a"] if t["s"] == "in_progress" and t["a"] else t["c"], t["s"]))
    else:
        return None
    return plan_summary(items, s["ts"])


def _subagent_finished(jl, size):
    """True when the subagent's own transcript ends on a final answer.

    The window widens until it holds a whole assistant or user line: a
    final report longer than the first window would otherwise be cut off
    and read as "still running"."""
    for n in (16384, 262144, 2097152):
        # tail() already drops a window's partial first line.
        for line in reversed(tail(jl, n).split(b"\n")):
            if b'"type":"assistant"' in line:
                return b'"stop_reason":"end_turn"' in line
            if b'"type":"user"' in line:
                return False
        if size <= n:
            break
    return False


def claude_subagents(transcript, s):
    """Running subagents of one Claude Code session, parents before children."""
    if not transcript.endswith(".jsonl"):
        return []
    sub = transcript[:-len(".jsonl")] + "/subagents"
    fin = dict((s or {}).get("fin") or {})
    done_tu = dict((s or {}).get("done_tu") or {})
    # Launched in the background and not yet notified: a positive "still
    # running" signal, so silence (a 20-minute nix build writes nothing to
    # the transcript) does not hide it.
    launched = {v["async"]: v.get("ts") or 0 for v in ((s or {}).get("pa") or {}).values() if v.get("async")}
    default_model = os.environ.get("CLAUDE_CODE_SUBAGENT_MODEL", "")
    t_now = now()
    metas = []
    for meta_path in glob.glob(os.path.join(sub, "agent-*.meta.json")):
        aid = os.path.basename(meta_path)[len("agent-"):-len(".meta.json")]
        jl = os.path.join(sub, "agent-%s.jsonl" % aid)
        try:
            st = os.stat(jl)
            with open(meta_path) as f:
                meta = json.load(f)
        except (OSError, ValueError):
            continue
        if isinstance(meta, dict):
            metas.append((aid, jl, st, meta))
    # A nested agent's completion lands in its PARENT subagent's transcript,
    # so a live parent's notifications count too.
    for aid, jl, st, meta in metas:
        if t_now - st.st_mtime <= STALE_S or aid in launched:
            ps = claude_state(jl) if any(m.get("parentAgentId") == aid for _, _, _, m in metas) else None
            for k, v in ((ps or {}).get("fin") or {}).items():
                fin[k] = max(v, fin.get(k, 0.0))
            for k, v in ((ps or {}).get("done_tu") or {}).items():
                done_tu[k] = max(v, done_tu.get(k, 0.0))
    found, seen_tu = [], set()
    for aid, jl, st, meta in metas:
        tu = str(meta.get("toolUseId") or "")
        seen_tu.add(tu)
        pending = aid in launched and t_now - launched[aid] <= 6 * 3600
        if t_now - st.st_mtime > STALE_S and not pending:
            continue
        marked = max(fin.get(aid, 0.0), done_tu.get(tu, 0.0))
        # Finished, unless it wrote again after that (a SendMessage resume).
        if marked and st.st_mtime <= marked + 5:
            continue
        if _subagent_finished(jl, st.st_size):
            continue
        model = ""
        for m in TAIL_MODEL_RE.findall(tail(jl, 32768)):
            model = m.decode("ascii", "replace")
        found.append({
            "id": aid, "type": str(meta.get("agentType") or "agent"),
            "desc": str(meta.get("description") or ""),
            "model": model or str(meta.get("model") or default_model or "inherit"),
            "depth": int(meta.get("spawnDepth") or 1), "parent": str(meta.get("parentAgentId") or ""),
            "started": getattr(st, "st_birthtime", st.st_ctime),
            "plan": claude_plan(claude_state(jl)),
        })
    for tu, p in ((s or {}).get("pa") or {}).items():
        if tu in seen_tu or tu in done_tu or (p.get("ts") and t_now - p["ts"] > 6 * 3600):
            continue
        found.append({"id": p.get("async") or tu, "type": p.get("t") or "agent", "desc": p.get("d", ""),
                      "model": p.get("m") or default_model or "inherit", "depth": 1, "parent": "",
                      "started": p.get("ts") or 0, "plan": None})
    # Parents first, each followed by its own children.
    found.sort(key=lambda a: a["started"])
    by_parent = {}
    for a in found:
        by_parent.setdefault(a["parent"] if a["depth"] > 1 else "", []).append(a)
    ids = {a["id"] for a in found}
    out = []

    def walk(key, depth):
        for a in by_parent.get(key, []):
            a["depth"] = depth
            out.append(a)
            walk(a["id"], depth + 1)
    walk("", 1)
    for key, group in list(by_parent.items()):   # orphans whose parent is not running
        if key and key not in ids:
            for a in group:
                if a not in out:
                    a["depth"] = 1
                    out.append(a)
                    walk(a["id"], 2)
    return out


def agent_line(a, indent=""):
    arrow = indent + "  " * (a.get("depth", 1) - 1) + c(DIM, "↳ ")
    head = c(CYAN, pretty_model(a.get("model")) or "?") + c(DIM, " · ") + a.get("type", "agent")
    if a.get("desc"):
        head += ": " + short(a["desc"], 44)
    pt = plan_text(a.get("plan"), 28)
    if pt:
        head += "  " + pt
    if a.get("started"):
        head += c(DIM, " · " + dur(now() - a["started"]))
    return arrow + head


def agent_lines(agents, indent=""):
    lines = [agent_line(a, indent) for a in agents[:MAX_AGENTS]]
    if len(agents) > MAX_AGENTS:
        lines.append(indent + c(DIM, "↳ +%d more" % (len(agents) - MAX_AGENTS)))
    return lines


def cmd_claude_lines(transcript):
    s = claude_state(transcript)
    lines = []
    pt = plan_text(claude_plan(s))
    if pt:
        lines.append(pt)
    lines += agent_lines(claude_subagents(transcript, s))
    if lines:
        print("\n".join(lines))


def cmd_claude_subagent_rows():
    """Claude Code's subagentStatusLine: one JSON override per visible row.

    Claude Code already draws `name · description · token count` in the agent
    panel under the prompt; the override adds what it lacks, the resolved
    model and the subagent's own plan bar."""
    try:
        payload = json.load(sys.stdin)
    except ValueError:
        return
    if not isinstance(payload, dict):
        return
    tp = str(payload.get("transcript_path") or "")
    sub = tp[:-len(".jsonl")] + "/subagents" if tp.endswith(".jsonl") else ""
    try:
        width = int(payload.get("columns") or 100)
    except (TypeError, ValueError):
        width = 100
    for t in payload.get("tasks") or []:
        if not isinstance(t, dict) or not t.get("id"):
            continue
        # One odd field (the schema is known from the docs only) costs that
        # row its override, never every row: an omitted id keeps the default.
        try:
            print(json.dumps({"id": str(t["id"]), "content": _subagent_row(t, sub, width)}))
        except (TypeError, ValueError, AttributeError, OverflowError):
            continue


def _subagent_row(t, sub, width):
    tid = str(t["id"])
    plan = None
    if sub and re.fullmatch(r"[A-Za-z0-9_-]+", tid):
        plan = claude_plan(claude_state(os.path.join(sub, "agent-%s.jsonl" % tid)))
    body = c(CYAN, pretty_model(t.get("model")) or "?")
    if t.get("effort"):
        body += c(DIM, " " + str(t["effort"]))
    body += c(DIM, " · ") + str(t.get("type") or t.get("name") or "agent")
    desc = t.get("description") or t.get("label") or ""
    if desc:
        body += ": " + short(desc, max(16, width // 3))
    pt = plan_text(plan, 28)
    if pt:
        body += "  " + pt
    extra = []
    st = t.get("startTime")
    if isinstance(st, (int, float)) and st > 0:
        extra.append(dur(now() - (st / 1000.0 if st > 1e11 else st)))
    if t.get("tokenCount"):
        extra.append(ktok(t["tokenCount"]) + " tok")
    if extra:
        body += c(DIM, " · " + " · ".join(extra))
    return body


# ── Codex ──────────────────────────────────────────────────────────────────

def codex_init():
    return {"id": "", "cwd": "", "start": 0.0, "model": "", "effort": "", "plan": [], "pts": 0.0,
            "tokens": 0, "ctx": 0, "win": 0, "running": False, "parent": "", "nick": "",
            "role": "", "apath": "", "last": 0.0}


def codex_feed(s, line):
    if b'"session_meta"' in line and not s["id"]:
        p = (loads(line) or {}).get("payload") or {}
        s["id"], s["cwd"] = str(p.get("id") or ""), str(p.get("cwd") or "")
        s["start"] = iso_epoch(p.get("timestamp"))
        s["parent"] = str(p.get("parent_thread_id") or "")
        s["nick"], s["role"] = str(p.get("agent_nickname") or ""), str(p.get("agent_role") or "")
        s["apath"] = str(p.get("agent_path") or "")
        return
    if b'"turn_context"' in line:
        p = (loads(line) or {}).get("payload") or {}
        if p.get("model"):
            s["model"] = str(p["model"])
        s["effort"] = str(p.get("effort") or p.get("reasoning_effort") or s["effort"] or "")
    elif b'"update_plan"' in line and b'"function_call"' in line:
        obj = loads(line) or {}
        p = obj.get("payload") or {}
        if p.get("name") == "update_plan":
            args = p.get("arguments") or {}
            if isinstance(args, str):
                try:
                    args = json.loads(args)
                except ValueError:
                    args = {}
            if isinstance(args, dict) and isinstance(args.get("plan"), list):
                s["plan"] = [{"c": str(x.get("step", "")), "s": str(x.get("status", "pending"))}
                             for x in args["plan"] if isinstance(x, dict)]
                s["pts"] = iso_epoch(obj.get("timestamp"))
    elif b'"plan_update"' in line:
        obj = loads(line) or {}
        p = obj.get("payload") or {}
        if p.get("type") == "plan_update" and isinstance(p.get("plan"), list):
            s["plan"] = [{"c": str(x.get("step", "")), "s": str(x.get("status", "pending"))}
                         for x in p["plan"] if isinstance(x, dict)]
            s["pts"] = iso_epoch(obj.get("timestamp"))
    elif b'"token_count"' in line:
        info = ((loads(line) or {}).get("payload") or {}).get("info") or {}
        tot = (info.get("total_token_usage") or {}).get("total_tokens")
        last = (info.get("last_token_usage") or {}).get("input_tokens")
        if tot:
            s["tokens"] = int(tot)
        if last:
            s["ctx"] = int(last)
        if info.get("model_context_window"):
            s["win"] = int(info["model_context_window"])
    elif b'"task_started"' in line:
        s["running"] = True
    elif b'"task_complete"' in line or b'"turn_aborted"' in line:
        s["running"] = False
    s["last"] = line_ts(line) or s["last"]


def codex_state(path):
    return scan("codex", path, codex_init, codex_feed)


def codex_plan(s):
    if not s or not s.get("plan"):
        return None
    return plan_summary([(x["c"], x["s"]) for x in s["plan"]], s.get("pts", 0))


def codex_rollouts(codex_home, max_age_s):
    out = []
    t_now = now()
    for p in glob.glob(os.path.join(codex_home, "sessions", "*", "*", "*", "rollout-*.jsonl")):
        try:
            m = os.stat(p).st_mtime
        except OSError:
            continue
        if t_now - m <= max_age_s:
            out.append((m, p))
    out.sort(reverse=True)
    return [p for _, p in out]


def codex_children(parent_id, rollouts):
    needle = ('"parent_thread_id":"%s"' % parent_id).encode()
    kids = []
    for p in rollouts:
        try:
            with open(p, "rb") as f:
                head = f.read(4096)
        except OSError:
            continue
        if needle in head:
            s = codex_state(p)
            if s and s.get("running"):
                kids.append({"id": s["id"], "type": s.get("role") or "agent",
                             "desc": (s.get("nick") + " " if s.get("nick") else "") + (s.get("apath") or ""),
                             "model": s.get("model"), "depth": 1, "parent": "",
                             "started": s.get("start"), "plan": codex_plan(s)})
    return kids


def codex_names(codex_home):
    names = {}
    try:
        with open(os.path.join(codex_home, "session_index.jsonl"), "rb") as f:
            for line in f:
                o = loads(line)
                if isinstance(o, dict) and o.get("id") and o.get("thread_name"):
                    names[o["id"]] = o["thread_name"]
    except OSError:
        pass
    return names


# ── agy ────────────────────────────────────────────────────────────────────

AGY_HOME = os.path.join(HOME, ".gemini", "antigravity-cli")
CHECK_RE = re.compile(r"^\s*[-*]\s*\[([ xX/])\]\s*(.+?)\s*$")


def agy_task_plan(brain_dir):
    """agy's planning-mode task.md: `[ ]` todo, `[/]` in progress, `[x]` done."""
    path = os.path.join(brain_dir, "task.md")
    try:
        with open(path, encoding="utf-8", errors="replace") as f:
            text = f.read(262144)
        mtime = os.stat(path).st_mtime
    except OSError:
        return None
    items = []
    for line in text.splitlines():
        m = CHECK_RE.match(line)
        if m:
            mark = m.group(1)
            st = "completed" if mark in "xX" else "in_progress" if mark == "/" else "pending"
            name = m.group(2).strip()
            # Unwrap a name that is ONE code span; stripping backticks from
            # both ends cut the closing one off "Count the files in `scripts/`".
            if len(name) > 1 and name[0] == name[-1] == "`" and name.count("`") == 2:
                name = name[1:-1]
            items.append((name, st))
    return plan_summary(items, mtime)


def agy_brain_dir(payload):
    tp = str(payload.get("transcript_path") or "")
    # <appDataDir>/brain/<conversation-id>/.system_generated/logs/transcript.jsonl
    # The payload's transcript_path can name a directory that does not exist:
    # measured 2026-09-27 on agy 1.2.11 it pointed at ~/.gemini/antigravity/
    # brain/<id>/ while the conversation (task.md included) lives under
    # ~/.gemini/antigravity-cli/brain/<id>/, so the bar never showed. Take the
    # transcript's directory only if it exists; else the conversation id under
    # AGY_HOME.
    parts = tp.split(os.sep)
    if "brain" in parts:
        i = len(parts) - 1 - parts[::-1].index("brain")
        if i + 1 < len(parts):
            d = os.sep.join(parts[:i + 2])
            if os.path.isdir(d):
                return d
    conv = str(payload.get("conversation_id") or payload.get("session_id") or "")
    if re.fullmatch(r"[A-Za-z0-9_-]+", conv):
        return os.path.join(AGY_HOME, "brain", conv)
    return ""


def _first(d, *keys):
    for k in keys:
        v = d.get(k)
        if isinstance(v, dict):
            v = v.get("display_name") or v.get("name") or v.get("id")
        if v:
            return str(v)
    return ""


def cmd_agy_lines(with_model):
    raw = sys.stdin.read()
    try:
        payload = json.loads(raw)
    except ValueError:
        payload = {}
    if not isinstance(payload, dict):
        payload = {}
    if os.environ.get("AGENT_PROGRESS_CAPTURE"):
        # Opt-in: the agy payload's schema is only known from the binary's
        # type names, and this is how a live run shows its real shape.
        _save(os.path.join(CACHE, "agy-payload.json"), payload)
    brain = agy_brain_dir(payload)
    plan = agy_task_plan(brain) if brain else None
    model = _first(payload, "model")
    parts = []
    if with_model:
        parts.append(c(CYAN, short(model or "agy", 28)))
    pt = plan_text(plan, 36)
    if pt:
        parts.append(pt)
    started = 0.0
    cost = payload.get("cost") if isinstance(payload.get("cost"), dict) else {}
    for k in ("total_duration_ms", "duration_ms"):
        if isinstance(cost.get(k), (int, float)) and cost[k] > 0:
            started = now() - cost[k] / 1000.0
    if not started and brain:
        try:
            st = os.stat(brain)
            started = getattr(st, "st_birthtime", st.st_ctime)
        except OSError:
            pass
    if started:
        parts.append(c(DIM, dur(now() - started)))
    lines = [c(DIM, " · ").join(parts)] if parts else []
    agents = []
    for sa in payload.get("subagents") or []:
        if not isinstance(sa, dict):
            continue
        status = str(sa.get("status") or "").lower()
        if status and status not in ("running", "active", "in_progress", "working", "pending"):
            continue
        agents.append({"type": _first(sa, "agent_name", "name", "type") or "subagent",
                       "desc": _first(sa, "description", "title", "task"),
                       "model": _first(sa, "model", "model_display_name"), "depth": 1, "started": 0})
    lines += agent_lines(agents)
    # For agent-board: agy's session state is otherwise private to the
    # process, so the status line leaves a small summary (no quota, no email).
    conv = str(payload.get("conversation_id") or os.path.basename(brain) or "")
    if re.fullmatch(r"[A-Za-z0-9_-]+", conv):
        ws = payload.get("workspace") if isinstance(payload.get("workspace"), dict) else {}
        cw = payload.get("context_window") if isinstance(payload.get("context_window"), dict) else {}
        _save(os.path.join(CACHE, "agy", conv + ".json"), {
            "conv": conv, "title": str(payload.get("conversation_title") or "")[:120],
            "model": model[:80], "cwd": str(ws.get("current_dir") or payload.get("cwd") or ""),
            "ctx_pct": cw.get("used_percentage"), "brain": brain, "ts": now(),
            "started": started, "agents": len(agents)})
    if lines:
        print("\n".join(lines))


# ── agent-board ────────────────────────────────────────────────────────────

def parse_etime(s):
    """ps etime ([[dd-]hh:]mm:ss) to seconds."""
    days = 0
    if "-" in s:
        d, s = s.split("-", 1)
        days = int(d)
    parts = [int(x) for x in s.split(":")]
    while len(parts) < 3:
        parts.insert(0, 0)
    return days * 86400 + parts[0] * 3600 + parts[1] * 60 + parts[2]


def procs():
    """[{pid, name, age, cwd}] for codex and agy processes (Claude has a registry)."""
    import subprocess  # here, not at the top: 7 ms the status lines never need
    fake = os.environ.get("AGENT_PROGRESS_PROCS")
    if fake:
        try:
            with open(fake) as f:
                return json.load(f)
        except (OSError, ValueError):
            return []
    try:
        out = subprocess.run(["/bin/ps", "-axo", "pid=,etime=,args="], capture_output=True,
                             text=True, timeout=5).stdout
    except (OSError, subprocess.SubprocessError):
        return []
    found = []
    for line in out.splitlines():
        f = line.split(None, 2)
        if len(f) < 3:
            continue
        argv = f[2].split()
        name = os.path.basename(argv[0]) if argv else ""
        if name not in ("codex", "agy"):
            continue
        # Codex 0.157.1 also runs `codex app-server --managed-daemon` (and its
        # pid-update-loop) under launchd: a HOST for threads that clients such
        # as the TUI and the desktop app talk to, not a session of its own
        # (measured 2026-09-27: two such processes, parent pid 1, and the
        # thread's rollout written with no TUI process at all).
        kind = "daemon" if "app-server" in argv[1:3] else "cli"
        if "pid-update-loop" in argv:
            continue
        try:
            found.append({"pid": int(f[0]), "name": name, "age": parse_etime(f[1]), "kind": kind})
        except ValueError:
            continue
    if found:
        try:
            out = subprocess.run(["/usr/sbin/lsof", "-a", "-d", "cwd", "-Fpn", "-p",
                                  ",".join(str(p["pid"]) for p in found)],
                                 capture_output=True, text=True, timeout=5).stdout
        except (OSError, subprocess.SubprocessError):
            out = ""
        cwd, pid = {}, None
        for line in out.splitlines():
            if line.startswith("p"):
                pid = int(line[1:])
            elif line.startswith("n") and pid:
                cwd[pid] = line[1:]
        for p in found:
            p["cwd"] = cwd.get(p["pid"], "")
    return found


def alive(pid):
    try:
        os.kill(int(pid), 0)
        return True
    except (OSError, ValueError):
        return False


def claude_rows():
    rows = []
    dirs = set(glob.glob(os.path.join(HOME, ".claude"))) | set(glob.glob(os.path.join(HOME, ".claude-*")))
    if os.environ.get("CLAUDE_CONFIG_DIR"):
        dirs.add(os.environ["CLAUDE_CONFIG_DIR"])
    for cfg in sorted(dirs):
        for sp in glob.glob(os.path.join(cfg, "sessions", "*.json")):
            try:
                with open(sp) as f:
                    reg = json.load(f)
            except (OSError, ValueError):
                continue
            if not isinstance(reg, dict) or not alive(reg.get("pid")):
                continue
            sid = str(reg.get("sessionId") or "")
            tps = glob.glob(os.path.join(cfg, "projects", "*", sid + ".jsonl")) if sid else []
            tp = max(tps, key=os.path.getmtime) if tps else ""
            s = claude_state(tp) if tp else None
            rows.append({"tool": "claude", "name": str(reg.get("name") or sid[:8]),
                         "cwd": str(reg.get("cwd") or ""), "model": (s or {}).get("model", ""),
                         "status": str(reg.get("status") or ""),
                         "elapsed": now() - float(reg.get("startedAt") or 0) / 1000.0 if reg.get("startedAt") else 0,
                         "tokens": "ctx " + ktok(s["ctx"]) if s and s.get("ctx") else "",
                         "plan": claude_plan(s), "agents": claude_subagents(tp, s) if tp else [],
                         "identity": os.path.basename(cfg)})
    return rows


def codex_default_model(codex_home):
    """The top-level `model = ...` of config.toml, for a thread with no turn yet."""
    try:
        with open(os.path.join(codex_home, "config.toml"), encoding="utf-8", errors="replace") as f:
            for line in f:
                if line.startswith("["):
                    break
                m = re.match(r'\s*model\s*=\s*"([^"]+)"', line)
                if m:
                    return m.group(1)
    except OSError:
        pass
    return ""


def codex_rows(ps):
    """One row per ACTIVE top-level Codex thread while any codex process runs.

    Threads, not processes: the app-server daemon writes rollouts for every
    client (TUI, desktop app), so a process's cwd says nothing about which
    rollout is its own. A thread is active while a turn is in flight (mtime
    within 2 h) or when its rollout changed inside the stale window. A codex
    CLI process with no rollout in its cwd since it started still gets a row."""
    mine = [p for p in ps if p.get("name") == "codex"]
    if not mine:
        return []
    codex_home = os.environ.get("CODEX_HOME") or os.path.join(HOME, ".codex")
    rollouts = codex_rollouts(codex_home, 12 * 3600)
    names = codex_names(codex_home)
    fallback_model = codex_default_model(codex_home)
    t_now = now()
    rows, seen_cwd_since = [], []
    for r in rollouts:
        s = codex_state(r)
        if not s or not s.get("id") or s.get("parent"):
            continue
        age = t_now - os.path.getmtime(r)
        if not ((s.get("running") and age <= 7200) or age <= STALE_S):
            continue
        # Written to since the CLI started, not begun since: `codex resume`
        # continues an older thread.
        seen_cwd_since.append((s.get("cwd", ""), t_now - age))
        tok = ""
        if s.get("ctx"):
            tok = "ctx " + ktok(s["ctx"]) + ("/" + ktok(s["win"]) if s.get("win") else "")
        model = s.get("model") or fallback_model
        rows.append({"tool": "codex", "name": names.get(s["id"], s["id"][:8]), "cwd": s.get("cwd", ""),
                     "model": model + (" " + s["effort"] if s.get("effort") else ""),
                     "status": "working" if s.get("running") else "idle",
                     "elapsed": t_now - s["start"] if s.get("start") else 0,
                     "tokens": tok, "plan": codex_plan(s), "agents": codex_children(s["id"], rollouts)})
    for p in mine:
        if p.get("kind") != "cli":
            continue
        started = t_now - p.get("age", 0)
        if any(cwd == p.get("cwd") and st >= started - 60 for cwd, st in seen_cwd_since):
            continue
        rows.append({"tool": "codex", "name": "pid %d" % p["pid"], "cwd": p.get("cwd", ""),
                     "model": fallback_model, "status": "no thread yet", "elapsed": p.get("age", 0),
                     "tokens": "", "plan": None, "agents": []})
    return rows


def agy_rows(ps):
    mine = [p for p in ps if p.get("name") == "agy"]
    if not mine:
        return []
    summaries = []
    for sp in glob.glob(os.path.join(CACHE, "agy", "*.json")):
        try:
            with open(sp) as f:
                summaries.append(json.load(f))
        except (OSError, ValueError):
            continue
    summaries.sort(key=lambda x: -float(x.get("ts") or 0))
    default_model = ""
    try:
        with open(os.path.join(AGY_HOME, "settings.json")) as f:
            default_model = str(json.load(f).get("model") or "")
    except (OSError, ValueError):
        pass
    rows, used = [], set()
    for p in sorted(mine, key=lambda x: x.get("age", 0)):
        started = now() - p.get("age", 0)
        summ = None
        for sm in summaries:
            if sm.get("conv") in used or float(sm.get("ts") or 0) < started:
                continue
            if p.get("cwd") and sm.get("cwd") and sm["cwd"] != p["cwd"]:
                continue
            summ = sm
            break
        brain = ""
        if summ:
            used.add(summ.get("conv"))
            brain = summ.get("brain") or ""
        else:
            # No status-line summary yet: the newest conversation this
            # process can have written.
            cands = [d for d in glob.glob(os.path.join(AGY_HOME, "brain", "*"))
                     if os.path.isdir(d) and os.path.getmtime(d) >= started]
            brain = max(cands, key=os.path.getmtime) if cands else ""
        tok = ""
        if summ and isinstance(summ.get("ctx_pct"), (int, float)):
            tok = "ctx %d%%" % summ["ctx_pct"]
        rows.append({"tool": "agy", "name": (summ or {}).get("title") or os.path.basename(brain)[:8] or "pid %d" % p["pid"],
                     "cwd": p.get("cwd") or (summ or {}).get("cwd", ""),
                     "model": (summ or {}).get("model") or default_model, "status": "",
                     "elapsed": p.get("age", 0), "tokens": tok,
                     "plan": agy_task_plan(brain) if brain else None, "agents": []})
    return rows


def board_rows():
    ps = procs()
    return claude_rows() + codex_rows(ps) + agy_rows(ps)


def render_board(rows):
    out = [c(BOLD, "agent-board") + c(DIM, "  %s  %d session%s" % (
        time.strftime("%Y-%m-%d %H:%M:%S", time.localtime(now())), len(rows), "" if len(rows) == 1 else "s"))]
    if not rows:
        out.append(c(DIM, "  no Claude, Codex or agy session is running"))
    for r in rows:
        cwd = r.get("cwd", "")
        if cwd.startswith(HOME):
            cwd = "~" + cwd[len(HOME):]
        head = "%s %s  %s" % (c(MAG, "%-6s" % r["tool"].upper()), c(BOLD, short(r.get("name", ""), 36)), c(DIM, short(cwd, 44)))
        meta = [c(CYAN, pretty_model(r.get("model")) or "model ?")]
        if r.get("status"):
            meta.append(r["status"])
        if r.get("elapsed"):
            meta.append(dur(r["elapsed"]))
        if r.get("tokens"):
            meta.append(r["tokens"])
        out.append("")
        out.append(head)
        out.append("       " + c(DIM, " · ").join(meta))
        pt = plan_text(r.get("plan"), 60)
        out.append("       " + (pt or c(DIM, "no plan")))
        out += agent_lines(r.get("agents") or [], indent="       ")
    return "\n".join(out)


def cmd_board(once, interval, as_json):
    if as_json:
        print(json.dumps(board_rows(), indent=1, default=str))
        return
    if once:
        print(render_board(board_rows()))
        return
    try:
        while True:
            text = render_board(board_rows())
            sys.stdout.write("\033[H\033[2J" + text + "\n")
            sys.stdout.flush()
            time.sleep(interval)
    except KeyboardInterrupt:
        pass


def main(argv):
    global PLAIN
    if "--plain" in argv:
        PLAIN = True
        argv = [a for a in argv if a != "--plain"]
    if not argv:
        sys.stderr.write(__doc__)
        return 2
    cmd = argv[0]
    if cmd == "claude-lines":
        tp = argv[argv.index("--transcript") + 1] if "--transcript" in argv else ""
        if tp:
            cmd_claude_lines(tp)
    elif cmd == "claude-subagent-rows":
        cmd_claude_subagent_rows()
    elif cmd == "agy-lines":
        cmd_agy_lines("--with-model" in argv)
    elif cmd == "board":
        interval = float(argv[argv.index("--interval") + 1]) if "--interval" in argv else 2.0
        cmd_board("--once" in argv, interval, "--json" in argv)
    elif cmd == "json" and len(argv) == 3:
        kind, path = argv[1], argv[2]
        if kind == "claude":
            s = claude_state(path)
            print(json.dumps({"plan": claude_plan(s), "agents": claude_subagents(path, s),
                              "model": (s or {}).get("model", ""), "ctx": (s or {}).get("ctx", 0)}, default=str))
        elif kind == "codex":
            s = codex_state(path)
            print(json.dumps({"plan": codex_plan(s), "model": (s or {}).get("model", ""),
                              "effort": (s or {}).get("effort", ""), "running": (s or {}).get("running"),
                              "tokens": (s or {}).get("tokens", 0), "parent": (s or {}).get("parent", "")}))
        elif kind == "agy":
            print(json.dumps({"plan": agy_task_plan(path)}))
        else:
            return 2
    else:
        sys.stderr.write(__doc__)
        return 2
    return 0


if __name__ == "__main__":
    try:
        sys.exit(main(sys.argv[1:]))
    except BrokenPipeError:
        sys.exit(0)
