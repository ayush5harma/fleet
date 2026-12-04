"""fleet setups: what is running now, with dead entries dropped on every read."""
import os
import sys

from fleetlib import common
from fleetlib.cmd_up import connect, live_setups

SUMMARY = "list running setups (every read re-checks that they are alive)"


def main(argv):
    if any(a != "--json" for a in argv):
        sys.stderr.write("usage: fleet setups [--json]\n")
        return 2
    setups = live_setups(connect())
    if "--json" in argv:
        common.emit({"setups": setups})
        return 0
    home = os.path.expanduser("~")
    for s in setups:
        repo = s["repo"] or "-"
        repo = "~" + repo[len(home):] if repo.startswith(home) else repo
        print("%-16s pid %-6d port %-6s %-9s %s  %s" % (
            s["name"], s["pid"], s["port"] or "-", s["state"], repo, " ".join(s["cmd"])))
    return 0
