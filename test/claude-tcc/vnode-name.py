#!/usr/bin/env python3
"""Which of a hardlinked executable's names macOS reports for a running process.

    vnode-name.py <pid> <flood-path> [-- <command> [args...]]

Prints `proc_pidpath(<pid>)` as seen by a thread that has looked neither name
up itself, after (1) 25 concurrent processes have looked up <flood-path> and
(2) <command>, if given, has run to completion (its output discarded).

Why the flood (measured 2026-09-27 on APFS, macOS 27.2): for a file with two
hardlinked names the kernel keeps about twelve per-thread records of which
name each thread last looked it up by; a thread with a record is told ITS
name, and a thread without one is told the name of the most recent lookup by
anyone. Thirteen or more concurrent lookups by other threads evict the oldest
record, so this asker, whatever record it may have inherited from a recycled
thread, ends up in the second group -- the position of a TCC worker thread
that holds no record of its own. The flood also makes <flood-path> the most
recent name, so what is printed afterwards is exactly what <command>'s LAST
lookup left behind.
"""
import ctypes
import subprocess
import sys

FLOOD = 25
libproc = ctypes.CDLL("/usr/lib/libproc.dylib")


def pidpath(pid):
    buf = ctypes.create_string_buffer(4096)
    if libproc.proc_pidpath(pid, buf, len(buf)) <= 0:
        return ""
    return buf.value.decode()


def main(argv):
    if len(argv) < 3:
        sys.exit(__doc__)
    pid, flood = int(argv[1]), argv[2]
    cmd = argv[4:] if len(argv) > 4 and argv[3] == "--" else []
    # Each child stays alive for the others' lookups, so the lookups come from
    # distinct live threads rather than one recycled one.
    kids = [subprocess.Popen(["/bin/sh", "-c", '[ -e "$1" ]; /bin/sleep 0.3', "_", flood])
            for _ in range(FLOOD)]
    for k in kids:
        k.wait()
    if cmd:
        subprocess.run(cmd, stdin=subprocess.DEVNULL, stdout=subprocess.DEVNULL,
                       stderr=subprocess.DEVNULL, check=False)
    print(pidpath(pid))


if __name__ == "__main__":
    main(sys.argv)
