"""fleet inventory: what each tool offers now."""
import json
import sys

from fleetlib import common, router

SUMMARY = "what each tool offers: collect (refresh the cache) | show [--json]"


def _show_text(inventory):
    for tool, info in inventory["tools"].items():
        state = "available" if info.get("available") else "absent"
        version = " " + info["version"] if info.get("version") else ""
        note = "  (stale: %s)" % info["error"] if info.get("stale") else ""
        print("%-7s %s%s%s" % (tool, state, version, note))
        for model in info.get("models", []):
            extra = "  effort %s" % model["effort"] if model.get("effort") else ""
            if model.get("efforts"):
                extra = "  efforts %s" % ",".join(model["efforts"])
            print("    %-28s %-22s %s%s" % (model["id"], model["family"], model.get("tier", "-"), extra))


def main(argv):
    as_json = "--json" in argv
    words = [a for a in argv if a != "--json"]
    if len(words) != 1 or words[0] not in ("collect", "show"):
        sys.stderr.write("usage: fleet inventory collect|show [--json]\n")
        return 2
    if words[0] == "collect":
        previous = common.load_json(router.inventory_path(), None)
        inventory = router.collect_inventory(online=True, previous=previous)
        common.atomic_write_json(router.inventory_path(), inventory)
        common.log_event("inventory", tools={t: len(i.get("models", [])) for t, i in inventory["tools"].items()})
    else:
        inventory = router.load_inventory()
    if as_json:
        common.emit(inventory)
    elif words[0] == "collect":
        # One line, because a launchd job's output lands in a log nobody reads.
        print("fleet: inventory collected: " + ", ".join(
            "%s %s" % (tool, "%d models" % len(info.get("models", [])) if info.get("available") else "absent")
            for tool, info in inventory["tools"].items()))
    else:
        _show_text(inventory)
    return 0
