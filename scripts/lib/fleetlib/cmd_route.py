"""fleet route: which tool, login, model, effort and MCP servers a piece of work gets."""
import argparse
import sys

from fleetlib import common, router

SUMMARY = "pick the tool, login, model and effort for a role (status 3: every candidate on hold)"


class _Parser(argparse.ArgumentParser):
    def error(self, message):
        sys.stderr.write("fleet route: %s\n" % message)
        sys.exit(2)


def _parser():
    p = _Parser(prog="fleet route", add_help=False)
    p.add_argument("--role", required=True)
    p.add_argument("--repo")
    p.add_argument("--task-file")
    p.add_argument("--transcript")
    mode = p.add_mutually_exclusive_group()
    mode.add_argument("--interactive", action="store_true")
    mode.add_argument("--delegated", action="store_true")
    p.add_argument("--prefer-tool", choices=["claude", "agy", "codex", "fm"])
    p.add_argument("--account")
    p.add_argument("--over", action="store_true")
    p.add_argument("--implementer-family")
    p.add_argument("--json", action="store_true")
    return p


def _line(answer):
    if answer.get("tool") is None:
        return "fleet: on hold until %d: %s" % (answer["hold_until"], answer["reason"])
    who = answer["tool"] + (" " + answer["account"] if answer.get("account") else "")
    return "%s: %s%s, %s. %s" % (who, answer["model"], " (%s)" % answer["effort"] if answer.get("effort") else "",
                                 answer["state"], answer["reason"])


def main(argv):
    args = _parser().parse_args(argv)
    if args.role not in router.roles_config()["roles"]:
        sys.stderr.write("fleet route: unknown role %s (%s)\n" % (args.role, ", ".join(router.roles_config()["roles"])))
        return 2
    request = {"role": args.role, "repo": args.repo, "task_file": args.task_file, "transcript": args.transcript,
               "interactive": args.interactive, "prefer_tool": args.prefer_tool,
               "account": args.account, "over": args.over, "implementer_family": args.implementer_family}
    try:
        status, answer = router.route(request)
    except router.RouteError as error:
        sys.stderr.write("fleet route: %s\n" % error)
        # Status 1 either way, so a launcher still fails open; --json lets
        # `agent-arm --list` tell "no candidate" from a route that failed.
        if args.json and isinstance(error, router.NoCandidate):
            common.emit({"tool": None, "no_candidate": True, "reason": str(error)})
        return 1
    except Exception as error:  # a launcher treats any failure as "carry on without fleet"
        sys.stderr.write("fleet route: internal error: %s: %s\n" % (type(error).__name__, error))
        return 1
    common.log_event("route", role=args.role, status=status, tool=answer.get("tool"),
                     account=answer.get("account"), model=answer.get("model"))
    if args.json:
        common.emit(answer)
    else:
        print(_line(answer))
    return status
