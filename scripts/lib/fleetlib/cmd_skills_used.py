"""fleet skills-used: which skills and agent types were actually invoked.

Counts three things from the local Claude Code transcripts, so that what is
not used can be left out of every session's start:

  skills   the `skill` input of the Skill tool
  agents   the `subagent_type` input of the Agent (older: Task) tool
  slash    commands typed by a person (`<command-name>/x</command-name>`), which
           never pass through the Skill tool but are how a skill or command is
           invoked by name

The transcripts are several GB. Only files modified in the last N days are
opened, each is read line by line as bytes, and a line is parsed only when it
contains one of the tool names or the command marker (Claude Code writes
compact JSON, so the marker strings carry no spaces). The run is bounded by
`--max-seconds`; a run that hit the bound says `partial: true`. Nothing from a
transcript is ever printed or written except a name and a count, and a name
that is not a plain identifier is counted as `(other)` so a stray string
cannot reach the keep-list or the terminal.

    fleet skills-used [--days N] [--json] [--write-keep-list FILE]
                      [--max-seconds S] [--projects-dir DIR ...]

Writes `cache/skills-used.json`. `--write-keep-list FILE` writes this host's
counts as FILE, which in the checkout is hosts/<host>/claude-skills-keep.json:
each Mac commits its own usage in its own folder, and
hosts/common/home/claude-dev.nix reads this Mac's file beside the shared
`always` list (claude-skills-keep.json at the root, hand-edited).
"""
import argparse
import glob
import json
import os
import re
import sys
import time

from fleetlib import common

SUMMARY = "skills and agent types actually invoked, from local transcripts"

DEFAULT_DAYS = 30
DEFAULT_MAX_SECONDS = 120.0
NAME_OK = re.compile(r"^[A-Za-z0-9][A-Za-z0-9_.:@/-]{0,79}$")
SLASH = re.compile(rb'"content":"<command-message>[^<]*</command-message>\\n<command-name>/?([^<\\"]{1,80})</command-name>')
TOOL_KEYS = (b'"name":"Skill"', b'"name":"Agent"', b'"name":"Task"')
SLASH_KEY = b"<command-message>"

def clean(name):
    return name if NAME_OK.match(name or "") else "(other)"


def bump(table, name):
    table[name] = table.get(name, 0) + 1


def transcript_files(roots, since):
    """`<root>/*/*.jsonl` modified at or after `since`, de-duplicated by real path
    (~/.claude-personal/projects is a link to ~/.claude/projects here)."""
    seen = set()
    found = []
    for root in roots:
        try:
            pattern = os.path.join(glob.escape(os.path.expanduser(root)), "*", "*.jsonl")
            candidates = glob.glob(pattern)
        except OSError:
            continue
        for path in candidates:
            try:
                real = os.path.realpath(path)
                if real in seen:
                    continue
                stat = os.stat(real)
            except OSError:
                continue
            seen.add(real)
            if stat.st_mtime >= since:
                found.append((real, stat.st_size))
    return found


def tool_uses(line):
    """The (tool, input) pairs of every tool_use block in one transcript line."""
    try:
        record = json.loads(line)
    except ValueError:
        return
    message = record.get("message") if isinstance(record, dict) else None
    content = message.get("content") if isinstance(message, dict) else None
    if not isinstance(content, list):
        return
    for block in content:
        if isinstance(block, dict) and block.get("type") == "tool_use" and isinstance(block.get("input"), dict):
            yield block.get("id"), block.get("name"), block["input"]


def scan(files, deadline):
    skills, agents, slash = {}, {}, {}
    seen_ids = set()
    scanned = scanned_bytes = 0
    partial = False
    for path, size in files:
        if time.monotonic() > deadline:
            partial = True
            break
        try:
            handle = open(path, "rb")
        except OSError:
            continue
        with handle:
            lines = 0
            for line in handle:
                lines += 1
                if lines % 20000 == 0 and time.monotonic() > deadline:
                    partial = True
                    break
                if any(key in line for key in TOOL_KEYS):
                    for tool_id, tool, tool_input in tool_uses(line):
                        if tool_id in seen_ids:
                            continue
                        if tool == "Skill" and isinstance(tool_input.get("skill"), str):
                            bump(skills, clean(tool_input["skill"]))
                        elif tool in ("Agent", "Task") and isinstance(tool_input.get("subagent_type"), str):
                            bump(agents, clean(tool_input["subagent_type"]))
                        else:
                            continue
                        if tool_id:
                            seen_ids.add(tool_id)
                if SLASH_KEY in line:
                    for match in SLASH.finditer(line):
                        bump(slash, clean(match.group(1).decode("utf-8", "replace")))
        scanned += 1
        scanned_bytes += size
        if partial:
            break
    return skills, agents, slash, scanned, scanned_bytes, partial


def refuse_wrong_target(path):
    """Stop before the scan when FILE is not a host's usage file.

    The command writes FILE whole. Pointed at the shared claude-skills-keep.json
    (the command the docs printed until 2026-12-03) it would leave a file with
    no `always`, losing every hand-kept name; and atomic_write_text creates
    missing folders, so a mistyped host would become a new host folder.
    """
    parent = os.path.dirname(path) or "."
    if not os.path.isdir(parent):
        common.die("skills-used: no folder %s -- FILE is hosts/<host>/claude-skills-keep.json, for a host that has a folder" % parent)
    try:
        with open(path, encoding="utf-8") as handle:
            existing = json.load(handle)
    except (OSError, ValueError):
        return  # absent, or not JSON: a usage file is this command's to (re)write
    if isinstance(existing, dict):
        for key in ("always", "hosts"):
            if key in existing:
                common.die("skills-used: %s holds `%s`, so it is not one host's usage and is not replaced -- "
                           "FILE is hosts/<host>/claude-skills-keep.json" % (path, key))


def write_keep_list(path, result):
    """Write this host's usage as its own file; the shared `always` list is not this command's."""
    document = {
        "_comment": [
            "Names and counts only, from `fleet skills-used --write-keep-list` run on this Mac.",
            "hosts/common/home/claude-dev.nix filters ECC per host: a host WITH this file keeps an ECC",
            "skill, command or agent only when its name is here or in `always` of the shared",
            "claude-skills-keep.json (an `ecc:` prefix is ignored) and leaves the rest out of the",
            "deployed copy; a host WITHOUT one keeps the whole pack.",
        ],
        "scanned_on": time.strftime("%Y-%m-%d", time.gmtime(result["generated_at"])),
        "days": result["days"],
        "partial": result["partial"],
        "skills": result["skills"],
        "agents": result["agents"],
        "slash": result["slash"],
    }
    common.atomic_write_text(path, json.dumps(document, indent=2, sort_keys=True) + "\n", mode=0o644)


def render_text(result):
    lines = ["scanned %d transcript(s) from the last %d day(s) in %.1fs%s"
             % (result["files_scanned"], result["days"], result["seconds"], " (partial: hit the time bound)" if result["partial"] else "")]
    for title, key in (("skills", "skills"), ("agent types", "agents"), ("typed commands", "slash")):
        table = result[key]
        lines.append("%s: %d" % (title, len(table)))
        for name, count in sorted(table.items(), key=lambda item: (-item[1], item[0])):
            lines.append("  %5d  %s" % (count, name))
    return "\n".join(lines) + "\n"


def main(argv):
    parser = argparse.ArgumentParser(prog="fleet skills-used", description=SUMMARY)
    parser.add_argument("--days", type=int, default=DEFAULT_DAYS)
    parser.add_argument("--json", action="store_true")
    parser.add_argument("--write-keep-list", metavar="FILE")
    parser.add_argument("--max-seconds", type=float, default=DEFAULT_MAX_SECONDS)
    parser.add_argument("--projects-dir", action="append", metavar="DIR",
                        help="transcript root (default: ~/.claude/projects and ~/.claude-personal/projects)")
    args = parser.parse_args(argv)
    if args.days < 1:
        sys.stderr.write("fleet skills-used: --days must be at least 1\n")
        return 2
    if args.write_keep_list:
        refuse_wrong_target(args.write_keep_list)
    roots = args.projects_dir or ["~/.claude/projects", "~/.claude-personal/projects"]

    started = time.monotonic()
    now = common.now()
    files = transcript_files(roots, now - args.days * 86400)
    skills, agents, slash, scanned, scanned_bytes, partial = scan(files, started + args.max_seconds)
    result = {
        "generated_at": int(now),
        "days": args.days,
        "files_scanned": scanned,
        "files_matched_by_age": len(files),
        "bytes_scanned": scanned_bytes,
        "seconds": round(time.monotonic() - started, 2),
        "partial": partial,
        "skills": skills,
        "agents": agents,
        "slash": slash,
    }
    common.atomic_write_json(os.path.join(common.ensure_dir(common.cache_dir()), "skills-used.json"), result)
    if args.write_keep_list:
        write_keep_list(args.write_keep_list, result)
    if args.json:
        common.emit(result)
    else:
        sys.stdout.write(render_text(result))
    return 0
