"""fleet rank: how the inventory's models compare for each role."""
import sys

from fleetlib import common, router

SUMMARY = "per role, the candidates in order: show [--json] [--role R] [--tool T] | refresh"


def _show_text(ranking):
    print("seed dated %s" % ranking.get("seed_date"))
    for role, block in ranking["roles"].items():
        print("%s  (scores %s, %s, floor %s, effort %s)" % (
            role, "+".join(block["scores"]), block["pick"], block["floor"], block["effort"]))
        for i, c in enumerate(block["candidates"], 1):
            if c["pinned"]:
                detail = "tried first when it fits"
            elif c["score"] is None:
                detail = "no score"
            else:
                detail = "%s %s %s" % (c["score"], c["source"], c["date"])
            flags = []
            if not c["ranked"] and not c["pinned"]:
                flags.append("unranked, beside %s" % c["placed_beside"] if c["placed_beside"] else "unranked")
            if c["demoted"]:
                flags.append("demoted %s points" % c["demoted"]["penalty"])
            if not c["eligible"]:
                flags.append("below the floor")
            print("  %2d. %-7s %-28s %-7s %s%s" % (i, c["tool"], c["model"], c["effort"] or "-", detail,
                                                  "  [" + "; ".join(flags) + "]" if flags else ""))


def _filtered(ranking, role, tool):
    roles = {}
    for name, block in ranking["roles"].items():
        if role and name != role:
            continue
        roles[name] = dict(block, candidates=[c for c in block["candidates"] if not tool or c["tool"] == tool])
    return dict(ranking, roles=roles)


def main(argv):
    args = list(argv)
    as_json = "--json" in args
    args = [a for a in args if a != "--json"]
    role = tool = None
    words = []
    while args:
        word = args.pop(0)
        if word in ("--role", "--tool") and args:
            if word == "--role":
                role = args.pop(0)
            else:
                tool = args.pop(0)
        else:
            words.append(word)
    if len(words) != 1 or words[0] not in ("show", "refresh"):
        sys.stderr.write("usage: fleet rank show [--json] [--role R] [--tool T] | refresh [--json]\n")
        return 2

    if words[0] == "refresh":
        inventory = router.load_inventory()
        days = router.roles_config().get("demotion", {}).get("window_days", 14)
        runs = router.run_records(common.now() - days * 86400)
        ranking = router.build_ranking(inventory, router.demotions_from_runs(runs))
        common.atomic_write_json(router.ranking_path(), ranking)
        common.log_event("rank-refresh", runs=len(runs), demotions=len(ranking["demotions"]))
        if not as_json:
            print("fleet: ranking rebuilt from the seed dated %s and %d run records; %d demotions" % (
                ranking["seed_date"], len(runs), len(ranking["demotions"])))
            return 0
    else:
        _, ranking = router.load_state()
    ranking = _filtered(ranking, role, tool)
    if as_json:
        common.emit(ranking)
    else:
        _show_text(ranking)
    return 0
