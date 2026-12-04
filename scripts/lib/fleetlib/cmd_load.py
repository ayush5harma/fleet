"""fleet load: how busy this Mac is, so a heavy job can decide to wait.

Memory pressure comes from /usr/bin/memory_pressure, whose last line gives the
free percentage the kernel itself uses, with /usr/bin/vm_stat as the fallback.
The pressure LEVEL is the kernel's own answer (a sysctl, 1 normal, 2 warn,
4 critical); when that is unavailable it is estimated from the free percentage.
"""
import os
import re
import sys

from fleetlib import common
from fleetlib.cmd_slot import connect as slots_connect, held, total

SUMMARY = "memory pressure, load average, CPU count and heavy slots in use"


def free_from_memory_pressure(text):
    match = re.search(r"free percentage:\s*(\d+)%", text)
    return int(match.group(1)) if match else None


def free_from_vm_stat(text):
    """Free share of RAM from vm_stat: free, inactive, speculative and purgeable pages count as available."""
    size = re.search(r"page size of (\d+) bytes", text)
    counts = {}
    for key in ("free", "inactive", "speculative", "purgeable", "active", "wired down", "occupied by compressor"):
        found = re.search(r"Pages %s:\s+(\d+)" % key, text)
        if found:
            counts[key] = int(found.group(1))
    if not size or not {"free", "active", "wired down"} <= set(counts):
        return None
    available = sum(counts.get(k, 0) for k in ("free", "inactive", "speculative", "purgeable"))
    everything = available + sum(counts.get(k, 0) for k in ("active", "wired down", "occupied by compressor"))
    return int(100 * available / everything) if everything else None


def level_from_free(free):
    return "normal" if free >= 30 else "warn" if free >= 15 else "critical"


def memory():
    free = None
    status, out, _ = common.run(["/usr/bin/memory_pressure"], timeout=5)
    if status == 0:
        free = free_from_memory_pressure(out)
    if free is None:
        status, out, _ = common.run(["/usr/bin/vm_stat"], timeout=5)
        free = free_from_vm_stat(out) if status == 0 else None
    level = None
    status, out, _ = common.run(["/usr/sbin/sysctl", "-n", "kern.memorystatus_vm_pressure_level"], timeout=3)
    if status == 0 and out.strip() in ("1", "2", "4"):
        level = {"1": "normal", "2": "warn", "4": "critical"}[out.strip()]
    elif free is not None:
        level = level_from_free(free)
    return {"free_percent": free, "pressure": level}


def main(argv):
    if any(a != "--json" for a in argv):
        sys.stderr.write("usage: fleet load [--json]\n")
        return 2
    slots = held(slots_connect())
    try:
        load = [round(x, 2) for x in os.getloadavg()]
    except OSError:
        load = None
    result = {"memory": memory(), "load_average": load, "cpus": os.cpu_count(),
              "heavy_slots": {"total": total(), "in_use": len(slots), "owners": [s["owner"] for s in slots]}}
    if "--json" in argv:
        common.emit(result)
        return 0
    mem = result["memory"]
    print("memory %s (%s%% free)  load %s on %s cpus  heavy slots %d/%d" % (
        mem["pressure"] or "unknown", mem["free_percent"] if mem["free_percent"] is not None else "?",
        " ".join(str(x) for x in load) if load else "?", result["cpus"], len(slots), total()))
    return 0
