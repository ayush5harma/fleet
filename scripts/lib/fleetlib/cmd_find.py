"""fleet find: has anyone already answered this?

Word overlap between the question asked and each finding's question and
summary, newest first. A finding made at another commit of the same repository
is marked stale, not hidden: it is a lead worth checking and not a fact.
"""
import os
import sys

from fleetlib import common
from fleetlib.cmd_claim import parse
from fleetlib.cmd_finding import all_findings, connect, head_commit, words
from fleetlib.cmd_sessions import repo_key

SUMMARY = "search findings by words in the question and summary; stale ones are marked, not hidden"

USAGE = "usage: fleet find TEXT [--repo P] [--json]\n"


def matches(query, repo=None, here=None):
    """`repo` filters; `here` is the path whose HEAD a finding is compared with (a worktree's own)."""
    wanted = words(query)
    if not wanted:
        return []
    needed = (len(wanted) + 1) // 2
    heads, found = {}, []
    if here:
        heads[here] = head_commit(here)
    for finding in all_findings(connect()):
        if repo is not None and finding["repo"] != repo:
            continue
        overlap = len(wanted & (words(finding["question"]) | words(finding["summary"])))
        if overlap < needed:
            continue
        stale = None
        if finding["commit"]:
            where = here or finding["repo"]
            if where not in heads:
                heads[where] = head_commit(where)
            if heads[where]:
                stale = heads[where] != finding["commit"]
        found.append(dict(finding, score=round(overlap / len(wanted), 2), stale=stale))
    return found


def main(argv):
    text = []
    while argv and not argv[0].startswith("--"):
        text.append(argv.pop(0))
    options = parse(argv, {"--repo"}, {"--json"})
    if not text or options is None:
        sys.stderr.write(USAGE)
        return 2
    repo = repo_key(options["--repo"]) if options.get("--repo") else None
    found = matches(" ".join(text), repo, os.path.realpath(common.expand(options["--repo"])) if repo else None)
    if "--json" in options:
        common.emit({"findings": found})
        return 0
    for f in found:
        print("%s%s\n    %s\n    note: %s" % ("[stale] " if f["stale"] else "", f["question"], f["summary"], f["path"]))
    return 0
