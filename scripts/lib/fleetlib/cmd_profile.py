"""fleet profile: what a task needs loaded, so a session starts with only that.

    fleet profile --repo P [--task-file F] [--transcript F] [--delegated] --json

Answers `{"mcp": [ids], "skills": [...], "rules": [...], "memory": [...],
"matched": [{"signal": ..., "server": ...}]}`. `mcp` is chosen by matching the
task text and the repo against each registry server's `signals`:

    keywords  plain words, whole-word and case-insensitive, in the task text
    patterns  regular expressions searched in the task text (case-sensitive:
              a pattern that wants either case says so with (?i))
    repos     regular expressions searched, case-insensitively, in the repo's
              git remote URLs and its path

Two more things attach a server, neither of them a list of words:

    links     a server marked `"links": true` reads web pages as the owner, so
              it takes any http(s) link in the task that no server's own
              pattern claims. A link to a ticket still goes to the ticket
              server alone; a link to a site nothing here knows goes to the
              browser (issue #378: a link was the whole task and attached
              nothing)
    used      with --transcript, a server the session already called a tool
              of. A resume has no prompt of its own, so the transcript it
              will load is the task: the prompts a person typed in it are
              matched like task text, and what the session used it keeps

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

from fleetlib import cmd_mcp_config, common, mcp_registry, transcript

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


def session_evidence(path):
    """(typed prompts, servers used) of the transcript at `path`; nothing without one."""
    return transcript.evidence(path, TASK_LIMIT) if path else ("", [])


def task_with(task, said):
    return "\n".join(part for part in (task, said) if part)


def open_reason(servers, task, said, used, had_transcript):
    """Why this profile must not be enforced as the whole list, or None.

    A list is enforced by starting the session with it and nothing else, and a
    session started that way cannot be given a server afterwards. Two answers
    of a resume are therefore not safe to enforce: one made from a transcript
    in which nothing could be read (no typed prompt, no server call: the list
    is empty because nothing was read, not because nothing is needed), and one
    for a session that called a server this registry does not list (a claude.ai
    connector, a browser extension's own), which a strict list would drop.

    A third is not about the session at all: a Mac the flake generated no
    Claude MCP catalog for (`sc.features.mcpConfigs` off, or not switched yet)
    has its servers added by the person with `claude mcp add`. A strict list
    there, even the empty one a prompt that matches nothing gets, would hide
    every one of them, and a list that does match could not be built without a
    catalog. The routing only narrows servers the flake itself generated."""
    if not cmd_mcp_config.has_catalog("claude"):
        return "no generated MCP catalog on this Mac: the servers here are the person's own, which a strict list would hide"
    if not had_transcript:
        return None
    listed = {claude_name(server) for server in servers}
    unlisted = [name for name in used if name not in listed]
    if unlisted:
        return "the session called servers this registry does not list: %s" % ", ".join(unlisted)
    if not (task or "").strip() and not said and not used:
        return "nothing in the transcript could be read as a prompt a person typed or a server call"
    return None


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


# A link as a person writes one in a prompt: up to the first space, quote or
# closing bracket, without the full stop or comma that ends the sentence.
LINK = re.compile(r"""(?i)https?://[^\s<>"'`)\]]+""")


def unclaimed_links(servers, task):
    """How many links in the task no server's own pattern matches."""
    links = {link.rstrip(".,;:!?") for link in LINK.findall(task or "")}
    for server in servers:
        for pattern in signals_of(server).get("patterns") or []:
            if not (links and isinstance(pattern, str) and pattern):
                continue
            try:
                links = {link for link in links if not re.search(pattern, link)}
            except re.error:
                pass  # `hits` reports a pattern that does not compile
    return len(links)


def claude_name(server):
    names = server.get("names")
    return (names.get("claude") if isinstance(names, dict) else None) or server["id"]


def choose(servers, task, strings, delegated=False, used=()):
    chosen, matched, withheld = [], [], []
    loose = unclaimed_links(servers, task)
    for server in servers:
        fired = hits(server, task, strings)
        # The signal says that a link matched, never the link: a signed link
        # is a credential, and `matched` is printed.
        if loose and server.get("links") is True:
            fired.append("links:unclaimed")
        if claude_name(server) in used:
            fired.append("used:" + claude_name(server))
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
    parser.add_argument("--transcript", default=None,
                        help="the Claude Code transcript a resume will load: its typed prompts and used servers count")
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
    said, used = session_evidence(args.transcript)
    mcp, matched, withheld = choose(servers, task_with(task, said), strings, args.delegated, used)
    answer = {
        "mcp": mcp,
        "skills": skills_used(),
        "rules": [],
        "memory": memory_lines(task, repo, strings),
        "matched": matched,
    }
    if args.delegated:
        answer["withheld"] = withheld
    why_open = open_reason(servers, task, said, used, bool(args.transcript))
    if why_open:
        answer["open"] = why_open
    if args.json:
        common.emit(answer)
    else:
        for key in ("mcp", "skills", "rules", "memory"):
            print("%-7s %s" % (key, ", ".join(answer[key]) or "-"))
        for item in matched:
            print("matched %s <- %s" % (item["server"], item["signal"]))
        for item in withheld if args.delegated else []:
            print("withheld %s: %s" % (item["server"], item["reason"]))
        if why_open:
            print("open    %s" % why_open)
    return 0
