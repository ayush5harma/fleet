"""fleet profile: what a task needs loaded, so a session starts with only that.

    fleet profile --repo P [--task-file F] [--delegated] --json

Answers `{"mcp": [ids], "skills": [...], "rules": [...], "memory": [...],
"matched": [{"signal": ..., "server": ...}]}`. `mcp` is chosen by matching the
task text and the repo against each registry server's `signals`:

    keywords  plain words, whole-word and case-insensitive, in the task text
    patterns  regular expressions searched in the task text (case-sensitive:
              a pattern that wants either case says so with (?i))
    repos     regular expressions searched, case-insensitively, in the repo's
              git remote URLs and its path

With --delegated nobody is at the keyboard, so the task's own words must not
attach a credentialed server: only a server the registry marks `headless` is
returned, and one that signs in through mcp-remote only once its grant file
exists. What matched but was dropped is listed under `withheld` with the reason,
so the caller can tell the person.

No task text and no repo match is an empty list, which is a real answer: a
session that needs no server gets none. An unreadable registry is NOT an
answer (status 1), so a launcher falls back to what it started before fleet.
"""
import argparse
import json
import os
import re
import sys

from fleetlib import common, mcp_registry

SUMMARY = "choose MCP servers, skills and memory for a task: --repo P [--task-file F] --json"

# A task prompt is a few paragraphs; a pasted log is not. The cap keeps a
# pattern's worst case bounded, and nothing a signal looks for sits past it.
TASK_LIMIT = 65536
MEMORY_LIMIT = 5
# A memory line must share two words with the task and repo, the task's words
# counting double. One shared word is nearly always a common one.
MEMORY_THRESHOLD = 1.5

STOP = frozenset(
    "the and for with that this from have has had was were are not but you your all any can will into over when "
    "what how why who which use used using new old add make get set run via per out off its still just then than "
    "also should would could about after before more most other some such only each both".split()
)


def read_task(path):
    if not path:
        return ""
    try:
        if path == "-":
            return sys.stdin.read(TASK_LIMIT)
        with open(path, encoding="utf-8", errors="replace") as handle:
            return handle.read(TASK_LIMIT)
    except OSError as error:
        mcp_registry.warn("profile: cannot read the task file (%s); choosing from the repo alone" % error.strerror)
        return ""


def repo_strings(repo):
    """What a `repos` pattern is searched in: the path, then every remote URL."""
    strings = [repo]
    status, out, _ = common.run(["git", "-C", repo, "config", "--get-regexp", r"^remote\..*\.url$"], timeout=3)
    if status == 0:
        for line in out.splitlines():
            parts = line.split(None, 1)
            if len(parts) == 2:
                strings.append(parts[1].strip())
    return strings


def keyword_regex(word):
    # \s+ for a space, so "pull request" also matches across a line break.
    body = re.escape(word).replace("\\ ", r"\s+")
    return re.compile(r"(?<![A-Za-z0-9_])" + body + r"(?![A-Za-z0-9_])", re.IGNORECASE)


def signals_of(server):
    signals = server.get("signals")
    return signals if isinstance(signals, dict) else {}


def hits(server, task, strings):
    """The signals of one server that fire, as `kind:value` strings."""
    found = []
    signals = signals_of(server)
    for word in signals.get("keywords") or []:
        if isinstance(word, str) and word and task and keyword_regex(word).search(task):
            found.append("keyword:" + word)
    for pattern in signals.get("patterns") or []:
        if not (isinstance(pattern, str) and pattern and task):
            continue
        try:
            if re.search(pattern, task):
                found.append("pattern:" + pattern)
        except re.error as error:
            mcp_registry.warn("profile: %s has a pattern that does not compile (%s): %s" % (server["id"], error, pattern))
    for pattern in signals.get("repos") or []:
        if not (isinstance(pattern, str) and pattern):
            continue
        try:
            if any(re.search(pattern, text, re.IGNORECASE) for text in strings):
                found.append("repo:" + pattern)
        except re.error as error:
            mcp_registry.warn("profile: %s has a repo pattern that does not compile (%s): %s" % (server["id"], error, pattern))
    return found


def choose(servers, task, strings, delegated=False):
    chosen, matched, withheld = [], [], []
    for server in servers:
        fired = hits(server, task, strings)
        if not fired:
            continue
        refusal = mcp_registry.headless_refusal(server) if delegated else None
        if refusal:
            withheld.append({"server": server["id"], "reason": refusal})
            continue
        chosen.append(server["id"])
        matched.extend({"signal": signal, "server": server["id"]} for signal in fired)
    return chosen, matched, withheld


def words(text):
    return {
        w for w in re.findall(r"[a-z0-9]+", text.lower())
        if len(w) >= 3 and w not in STOP and (not w.isdigit() or len(w) >= 4)
    }


def repo_words(repo, strings):
    """The repo's own name and its remotes' repo names: never the whole path, whose
    folder names (users, github) are in half the memory index."""
    names = [os.path.basename(repo)]
    for url in strings[1:]:
        tail = re.split(r"[/:]", url.rstrip("/"))[-1]
        names.append(re.sub(r"\.git$", "", tail))
    return words(" ".join(names))


def project_key(repo):
    """Claude Code's folder name for a project: every non-alphanumeric becomes a dash."""
    return re.sub(r"[^A-Za-z0-9]", "-", repo)


def index_entries(repo):
    """The memory index as `fleet memory index --project K --json` gives it.

    The command belongs to another package, so the shape is read loosely: a list
    of lines, or of objects, or an object holding such a list. FLEET_FAKE_MEMORY_INDEX
    names a JSON file used instead of the call.
    """
    fake = os.environ.get("FLEET_FAKE_MEMORY_INDEX")
    if fake:
        data = common.load_json(fake)
    else:
        fleet = os.path.join(mcp_registry.SCRIPTS, "fleet.py")
        argv = [sys.executable, fleet] if os.path.isfile(fleet) else ["fleet"]
        argv += ["memory", "index", "--project", project_key(repo), "--json"]
        status, out, _ = common.run(argv, timeout=5)
        if status != 0:
            mcp_registry.warn("profile: no memory index (fleet memory index exited %d); memory left empty" % status)
            return []
        try:
            data = json.loads(out)
        except ValueError:
            mcp_registry.warn("profile: fleet memory index did not answer JSON; memory left empty")
            return []
    if isinstance(data, dict):
        for key in ("entries", "index", "lines", "memory"):
            if isinstance(data.get(key), list):
                data = data[key]
                break
    return data if isinstance(data, list) else []


def entry_text(entry):
    """(line to show, text to match against) for one index entry, or None."""
    if isinstance(entry, str):
        return (entry, entry) if entry.strip() else None
    if isinstance(entry, dict):
        name = entry.get("name") or entry.get("title") or entry.get("file") or ""
        about = entry.get("description") or entry.get("hook") or entry.get("summary") or ""
        shown = entry.get("line") or (("%s: %s" % (name, about)) if name and about else name or about)
        match_text = ("%s %s" % (name, about)).strip() or shown
        return (shown, match_text) if shown else None
    return None


def memory_lines(task, repo, strings):
    wanted = words(task)
    context = repo_words(repo, strings) - wanted
    scored = []
    for position, entry in enumerate(index_entries(repo)):
        text = entry_text(entry)
        if text is None:
            continue
        have = words(text[1])
        score = len(wanted & have) + 0.5 * len(context & have)
        if score >= MEMORY_THRESHOLD:
            scored.append((-score, position, text[0]))
    scored.sort()
    return [line for _, _, line in scored[:MEMORY_LIMIT]]


def skills_used():
    """Names in cache/skills-used.json, which `fleet skills-used` writes; none when absent."""
    data = common.load_json(os.path.join(common.cache_dir(), "skills-used.json"), None)
    if isinstance(data, dict):
        data = data.get("skills", data)
    if isinstance(data, dict):
        items = list(data.keys())
    elif isinstance(data, list):
        items = [item.get("name") if isinstance(item, dict) else item for item in data]
    else:
        items = []
    names = []
    for item in items:
        if isinstance(item, str) and item and item not in names:
            names.append(item)
    return names


def main(argv):
    parser = argparse.ArgumentParser(prog="fleet profile", description=__doc__.split("\n")[0])
    parser.add_argument("--repo", default=None, help="the repo or folder the session starts in (default: the current one)")
    parser.add_argument("--task-file", default=None, help="a file holding the task text, or - for stdin")
    parser.add_argument("--delegated", action="store_true",
                        help="nobody is present: return only servers that work unattended, and say what was withheld")
    parser.add_argument("--json", action="store_true", help="one JSON object on stdout")
    args = parser.parse_args(argv)

    servers, why = mcp_registry.load_servers()
    if servers is None:
        mcp_registry.warn("profile: %s" % why)
        return 1
    repo = os.path.realpath(common.expand(args.repo) if args.repo else os.getcwd())
    task = read_task(args.task_file)
    strings = repo_strings(repo)
    mcp, matched, withheld = choose(servers, task, strings, args.delegated)
    answer = {
        "mcp": mcp,
        "skills": skills_used(),
        "rules": [],
        "memory": memory_lines(task, repo, strings),
        "matched": matched,
    }
    if args.delegated:
        answer["withheld"] = withheld
    if args.json:
        common.emit(answer)
    else:
        for key in ("mcp", "skills", "rules", "memory"):
            print("%-7s %s" % (key, ", ".join(answer[key]) or "-"))
        for item in matched:
            print("matched %s <- %s" % (item["server"], item["signal"]))
        for item in withheld if args.delegated else []:
            print("withheld %s: %s" % (item["server"], item["reason"]))
    return 0
