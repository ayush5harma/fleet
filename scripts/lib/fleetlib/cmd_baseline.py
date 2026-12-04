"""fleet baseline: the five numbers that say how heavy a session start is.

    fleet baseline [--json] [--runs N] [--project DIR]

1. fixed context in bytes: the rules in ~/.claude/rules that load in every
   session (those with no `paths:` frontmatter), the global CLAUDE.md and the
   project's memory index. Sizes come from stat and files are opened by path
   only to read their first lines: ~/.claude/rules lives in a Drive-backed
   folder that agent processes cannot LIST ("Operation not permitted") and
   some files in it cannot be read either, while stat still answers. When the
   folder cannot be listed a fixed list of the names the flake deploys is
   used and `rules.listed` says false.
2. installed skills (plain, plugin and plugin commands, which the skill
   listing carries too) and agent types (user and plugin; the built-in ones
   are not counted).
3. blocking hook time per tool call: every registered PreToolUse and
   PostToolUse command hook without `async: true` that is on the harmless
   list is run N times with a synthetic payload (state redirected to a
   scratch folder) and the median is taken; a tool call waits for the sum of
   the ones that match its name. A hook that could raise a dialog (the sudo
   one) or that is not on the harmless list is NEVER run and is listed as
   unmeasured.
4. the time of `claude --version`, median of three.

Writes `cache/baseline-<date>.json`. Never prints file content, only paths,
sizes and times.
"""
import argparse
import json
import os
import re
import shutil
import statistics
import subprocess
import sys
import tempfile
import time

from fleetlib import common

SUMMARY = "fixed context bytes, skill and agent counts, blocking hook time, claude start time"

# Hooks whose scripts are known to be pure (read the payload, append a row to
# a folder named by SC_DELEGATION_DIR, print at most a refusal): the only ones
# this command will execute. The sudo hook is the example of one it never will.
HARMLESS = ("claude-guard", "claude-delegation-guard")
CALL_EVENTS = ("PreToolUse", "PostToolUse")
CALL_TOOLS_REPORTED = ("Bash", "Read", "Edit")

# What the flake deploys into ~/.claude/rules, for when the folder cannot be
# listed. ECC's path-scoped language packs are not here: they do not load at
# session start.
KNOWN_RULES = (
    "global-memory.md", "model-routing.md", "dev-workflow.md", "safari-tabs.md",
    "agent-delegation.md", "agent-progress.md", "artifact-publication.md", "safari-background.md",
    # ECC's common pack, which every session loaded until 2026-11-30; a file
    # that is no longer there is skipped, so the list is right on both sides of
    # the removal.
) + tuple("ecc/common/%s.md" % n for n in (
    "agents", "code-review", "coding-style", "development-workflow", "git-workflow",
    "hooks", "patterns", "performance", "security", "testing"))
MEMORY_LOAD_CAP = 25000


def claude_dir():
    return os.environ.get("FLEET_CLAUDE_DIR") or common.expand("~/.claude")


def size_of(path):
    try:
        return os.stat(path).st_size
    except OSError:
        return None


def is_scoped(path):
    """True when the file's frontmatter carries `paths:`, so it loads only beside matching files."""
    try:
        with open(path, "rb") as handle:
            head = handle.read(800).decode("utf-8", "replace")
    except OSError:
        return None
    if not head.startswith("---"):
        return False
    frontmatter = head[3:].split("\n---", 1)[0]
    return any(line.startswith("paths:") for line in frontmatter.splitlines())


def rule_files(rules):
    """(relative path, listed) for every .md under the rules folder; the fixed list when it cannot be listed."""
    found = []
    try:
        for current, _dirs, files in os.walk(rules, onerror=_raise):
            for name in files:
                if name.endswith(".md"):
                    found.append(os.path.relpath(os.path.join(current, name), rules))
        return sorted(found), True
    except OSError:
        return [n for n in KNOWN_RULES if size_of(os.path.join(rules, n)) is not None], False


def _raise(error):
    raise error


def fixed_context(project):
    base = claude_dir()
    rules = os.path.join(base, "rules")
    names, listed = rule_files(rules)
    always = scoped = unknown_scope = 0
    for name in names:
        size = size_of(os.path.join(rules, name))
        if size is None:
            continue
        scope = is_scoped(os.path.join(rules, name))
        if scope:
            scoped += size
        else:
            always += size
            if scope is None:
                unknown_scope += 1
    claude_md = size_of(os.path.join(base, "CLAUDE.md")) or 0
    slug = re.sub(r"[^A-Za-z0-9]", "-", os.path.realpath(project))
    memory = size_of(os.path.join(base, "projects", slug, "memory", "MEMORY.md")) or 0
    return {
        "rules": {"bytes": always, "files": len(names), "scoped_bytes": scoped, "listed": listed,
                  "scope_unreadable": unknown_scope},
        "claude_md_bytes": claude_md,
        "memory_index_bytes": min(memory, MEMORY_LOAD_CAP),
        "total_bytes": always + claude_md + min(memory, MEMORY_LOAD_CAP),
    }


def count_glob(parent, depth_pattern):
    """Entries of `parent` matching the callable, or None when the folder cannot be listed."""
    try:
        return [e for e in os.listdir(parent) if depth_pattern(os.path.join(parent, e))]
    except OSError:
        return None


def installed():
    base = claude_dir()
    skills_root = os.path.join(base, "skills")
    plain = plugin_skills = plugin_commands = plugin_agents = 0
    unlistable = []
    plugins = count_glob(skills_root, os.path.isdir)
    if plugins is None:
        unlistable.append("skills")
        plugins = []
    for name in plugins:
        root = os.path.join(skills_root, name)
        if os.path.isfile(os.path.join(root, "SKILL.md")):
            plain += 1
        for sub, is_entry in (("skills", lambda p: os.path.isfile(os.path.join(p, "SKILL.md"))),
                              ("commands", lambda p: p.endswith(".md")),
                              ("agents", lambda p: p.endswith(".md"))):
            entries = count_glob(os.path.join(root, sub), is_entry) or []
            if sub == "skills":
                plugin_skills += len(entries)
            elif sub == "commands":
                plugin_commands += len(entries)
            else:
                plugin_agents += len(entries)
    user_agents = count_glob(os.path.join(base, "agents"), lambda p: p.endswith(".md"))
    if user_agents is None:
        unlistable.append("agents")
    return {
        "skills": plain + plugin_skills,
        "skills_plain": plain,
        "skills_plugin": plugin_skills,
        "plugin_commands": plugin_commands,
        "agent_types": (len(user_agents) if user_agents is not None else 0) + plugin_agents,
        "agent_types_plugin": plugin_agents,
        "agent_types_user": len(user_agents) if user_agents is not None else None,
        "unlistable": unlistable,
    }


def matches(matcher, tool):
    if matcher in (None, "", "*"):
        return True
    try:
        return re.fullmatch(matcher, tool) is not None
    except re.error:
        return matcher == tool


def payload_for(event, tool):
    payload = {"session_id": "fleet-baseline", "hook_event_name": event, "cwd": tempfile.gettempdir(),
               "tool_name": tool}
    if tool == "Bash":
        payload["tool_input"] = {"command": "true"}
    elif tool in ("Write", "Edit"):
        payload["tool_input"] = {"file_path": os.path.join(tempfile.gettempdir(), "fleet-baseline.txt"),
                                 "content": "hello", "new_string": "hello"}
    else:
        payload["tool_input"] = {"file_path": "/etc/hosts", "limit": 5, "pattern": "x"}
    if event == "PostToolUse":
        payload["tool_response"] = {"content": "ok"}
    return json.dumps(payload)


def run_hook(command, payload, env, runs):
    times = []
    for _ in range(runs):
        started = time.perf_counter()
        try:
            subprocess.run(["/bin/bash", "-c", command], input=payload, capture_output=True, text=True,
                           timeout=10, env=env, check=False)
        except (subprocess.TimeoutExpired, OSError):
            return None
        times.append((time.perf_counter() - started) * 1000.0)
    return statistics.median(times)


def blocking_hooks(runs):
    settings = common.load_json(os.path.join(claude_dir(), "settings.json"), {}) or {}
    registered = []
    for event in CALL_EVENTS:
        for entry in (settings.get("hooks") or {}).get(event) or []:
            for hook in entry.get("hooks") or []:
                if hook.get("type") == "command" and hook.get("command"):
                    registered.append({"event": event, "matcher": entry.get("matcher", "*"),
                                       "command": hook["command"], "async": bool(hook.get("async")),
                                       "median_ms": {}, "note": ""})
    scratch = tempfile.mkdtemp(prefix="fleet-baseline-")
    env = dict(os.environ, SC_DELEGATION_DIR=scratch, DELEGATE_GUARD="on", CLAUDE_SESSION_TITLE="off")
    try:
        for hook in registered:
            if hook["async"]:
                hook["note"] = "async: does not block the tool call"
                continue
            words = hook["command"].split()
            if not words or os.path.basename(words[0]) not in HARMLESS:
                hook["note"] = "not run: not on the harmless list (could raise a dialog or write state)"
                continue
            # One measurement per reported tool the hook matches: a hook's cost
            # depends on the payload (the delegation gate parses a Bash command
            # and stats a Read file). bash expands the leading ~ itself, as it
            # does when Claude Code runs the hook.
            for tool in CALL_TOOLS_REPORTED:
                if matches(hook["matcher"], tool):
                    ms = run_hook(hook["command"], payload_for(hook["event"], tool), env, runs)
                    if ms is not None:
                        hook["median_ms"][tool] = round(ms, 1)
            hook["note"] = "measured" if hook["median_ms"] else "did not finish"
    finally:
        shutil.rmtree(scratch, ignore_errors=True)
    per_call = {tool: round(sum(h["median_ms"].get(tool, 0.0) for h in registered if not h["async"]), 1)
                for tool in CALL_TOOLS_REPORTED}
    blocking = [h for h in registered if not h["async"]]
    return {
        "per_call_ms": per_call,
        "blocking_hooks": len(blocking),
        "async_hooks": len(registered) - len(blocking),
        "unmeasured": [h["command"] for h in blocking if not h["median_ms"]],
        "hooks": registered,
    }


def claude_start():
    binary = os.environ.get("FLEET_BASELINE_CLAUDE_BIN") or shutil.which("claude")
    if not binary:
        return {"median_ms": None, "version": None, "note": "claude is not on PATH"}
    times, version = [], None
    for _ in range(3):
        started = time.perf_counter()
        status, out, _err = common.run([binary, "--version"], timeout=20)
        times.append((time.perf_counter() - started) * 1000.0)
        if status != 0:
            return {"median_ms": None, "version": None, "note": "claude --version exited %s" % status}
        version = (out.strip().splitlines() or [""])[0][:60]
    return {"median_ms": round(statistics.median(times), 1), "version": version}


def render_text(result):
    fixed, counts, hooks, start = result["fixed_context"], result["installed"], result["hooks"], result["claude_start"]
    rules = fixed["rules"]
    lines = [
        "fixed context     %7.1f KB  (rules %.1f KB in %d files%s, CLAUDE.md %.1f KB, memory index %.1f KB; +%.1f KB path-scoped)"
        % (fixed["total_bytes"] / 1024, rules["bytes"] / 1024, rules["files"], "" if rules["listed"] else ", folder not listable",
           fixed["claude_md_bytes"] / 1024, fixed["memory_index_bytes"] / 1024, rules["scoped_bytes"] / 1024),
        "installed         %d skills (+%d plugin commands), %d agent types%s"
        % (counts["skills"], counts["plugin_commands"], counts["agent_types"],
           "" if not counts["unlistable"] else " (not listable: %s)" % ", ".join(counts["unlistable"])),
        "blocking hooks    %s per tool call (%d blocking, %d async%s)"
        % (", ".join("%s %.0f ms" % kv for kv in hooks["per_call_ms"].items()), hooks["blocking_hooks"], hooks["async_hooks"],
           "; unmeasured: %d" % len(hooks["unmeasured"]) if hooks["unmeasured"] else ""),
        "claude --version  %s" % ("%.0f ms (%s)" % (start["median_ms"], start["version"]) if start["median_ms"] is not None else start.get("note")),
    ]
    return "\n".join(lines) + "\n"


def main(argv):
    parser = argparse.ArgumentParser(prog="fleet baseline", description=SUMMARY)
    parser.add_argument("--json", action="store_true")
    parser.add_argument("--runs", type=int, default=7, help="runs per hook (median)")
    parser.add_argument("--project", default=os.getcwd(), help="project whose memory index is counted")
    args = parser.parse_args(argv)
    if args.runs < 1:
        sys.stderr.write("fleet baseline: --runs must be at least 1\n")
        return 2
    now = common.now()
    result = {
        "generated_at": int(now),
        "date": time.strftime("%Y-%m-%d", time.localtime(now)),
        "fixed_context": fixed_context(args.project),
        "installed": installed(),
        "hooks": blocking_hooks(args.runs),
        "claude_start": claude_start(),
    }
    common.atomic_write_json(os.path.join(common.ensure_dir(common.cache_dir()), "baseline-%s.json" % result["date"]), result)
    if args.json:
        common.emit(result)
    else:
        sys.stdout.write(render_text(result))
    return 0
