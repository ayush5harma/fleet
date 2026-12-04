"""fleet pause: stop all automatic work at once."""
import os
import sys

from fleetlib import common

SUMMARY = "stop automatic work; --off resumes, --check exits 0 while paused"


def main(argv):
    flag = os.path.join(common.state_dir(), "paused")
    if argv == ["--check"]:
        return 0 if common.paused() else 1
    if argv == ["--off"]:
        try:
            os.unlink(flag)
        except FileNotFoundError:
            pass
        common.log_event("resume")
        print("fleet: automatic work resumed")
        return 0
    if argv:
        sys.stderr.write("usage: fleet pause [--check | --off]\n")
        return 2
    common.ensure_dir(common.state_dir())
    with open(flag, "w", encoding="utf-8") as handle:
        handle.write("%d\n" % common.now())
    common.log_event("pause")
    print("fleet: automatic work paused; `fleet pause --off` resumes it")
    return 0
