#!/usr/bin/env python3
"""Give home-manager's rendered agent plists a launcher named after the job.

Usage: launchd-render.py AGENTS_DIR JOBS_JSON LAUNCHER_DIR

Run while home-manager's generation is built (hosts/common/home/
launchd-names.nix). home-manager always renders an agent that waits for the
store as `/bin/sh -c "/bin/wait4path /nix/store && exec ARGS"`; this replaces
AGENTS_DIR with plists whose ProgramArguments are LAUNCHER_DIR/<name> followed
by those same ARGS, so what runs is what home-manager decided, under the job's
own name. JOBS_JSON maps a plist's file name to that name, or to null for an
agent to leave as it is. Anything else than that shape stops the build: it
means home-manager's layout changed.
"""

import json
import os
import plistlib
import shlex
import shutil
import sys

WAIT = "/bin/wait4path /nix/store && exec "


def fail(message):
    sys.exit(f"launchd-render: {message} (home-manager's launchd module changed, or the agent is not what it declares)")


def main(agents_dir, jobs_file, launcher_dir):
    with open(jobs_file, encoding="utf-8") as handle:
        jobs = json.load(handle)
    if not os.path.isdir(agents_dir):
        if jobs:
            fail(f"no directory {agents_dir}")
        return
    plists = {name for name in os.listdir(agents_dir) if name.endswith(".plist")}
    if plists != set(jobs):
        fail(f"rendered {sorted(plists)} but declared {sorted(jobs)}")

    out = agents_dir + ".named"
    os.mkdir(out)
    for file_name, job in jobs.items():
        source = os.path.join(agents_dir, file_name)
        target = os.path.join(out, file_name)
        if job is None:
            shutil.copyfile(source, target)
            continue
        with open(source, "rb") as handle:
            plist = plistlib.load(handle)
        # launchd starts Program when a job has one, whatever its arguments say.
        if "Program" in plist:
            fail(f"{file_name} names a Program beside its ProgramArguments")
        args = plist.get("ProgramArguments", [])
        if len(args) != 3 or args[:2] != ["/bin/sh", "-c"] or not args[2].startswith(WAIT):
            fail(f"{file_name} does not start with /bin/sh -c '{WAIT}...': {args[:3]}")
        plist["ProgramArguments"] = [f"{launcher_dir}/{job}", *shlex.split(args[2][len(WAIT):])]
        with open(target, "wb") as handle:
            plistlib.dump(plist, handle)

    # home-manager links the directory out of the store; only the link goes.
    if os.path.islink(agents_dir):
        os.unlink(agents_dir)
    else:
        shutil.rmtree(agents_dir)
    os.rename(out, agents_dir)


if __name__ == "__main__":
    if len(sys.argv) != 4:
        print(__doc__, file=sys.stderr)
        sys.exit(2)
    main(*sys.argv[1:])
