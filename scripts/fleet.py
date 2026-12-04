#!/usr/bin/env python3
"""fleet: the one command every agent tool on this Mac runs.

Claude Code, Codex and agy can all run a shell command, so shared state is
reached through this command and not through a server that would have to stay
up. Each subcommand is one file, lib/fleetlib/cmd_<name>.py, found by name:
adding a command adds a file and edits nothing shared (.claude/rules/fleet.md).

    fleet help
    fleet <command> [args...]

Exit status: 0 done, 1 the command failed, 2 bad usage. Callers that sit on a
launch path treat any non-zero status as "carry on without fleet".
"""
import importlib.util
import os
import sys

HERE = os.path.dirname(os.path.realpath(__file__))
LIB = os.path.join(HERE, "lib")
CMD_DIR = os.path.join(LIB, "fleetlib")


def command_names():
    names = []
    for entry in sorted(os.listdir(CMD_DIR)):
        if entry.startswith("cmd_") and entry.endswith(".py"):
            names.append(entry[4:-3].replace("_", "-"))
    return names


def load(name):
    path = os.path.join(CMD_DIR, "cmd_" + name.replace("-", "_") + ".py")
    if not os.path.isfile(path):
        return None
    spec = importlib.util.spec_from_file_location("fleetlib.cmd_" + name.replace("-", "_"), path)
    module = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(module)
    return module


def usage(stream):
    stream.write("usage: fleet <command> [args...]\n\ncommands:\n")
    for name in command_names():
        try:
            summary = getattr(load(name), "SUMMARY", "")
        except Exception as error:  # a broken command must not hide the others
            summary = "(does not load: %s)" % error
        stream.write("  %-16s %s\n" % (name, summary))


def main(argv):
    # lib/ first, so `from fleetlib import common` resolves to the package and
    # never to this file, whatever name it is installed under.
    sys.path.insert(0, LIB)
    if not argv or argv[0] in ("help", "-h", "--help"):
        usage(sys.stdout)
        return 0
    module = load(argv[0])
    if module is None:
        sys.stderr.write("fleet: no such command: %s\n" % argv[0])
        usage(sys.stderr)
        return 2
    try:
        return int(module.main(argv[1:]) or 0)
    except BrokenPipeError:
        return 0
    except KeyboardInterrupt:
        return 130


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
