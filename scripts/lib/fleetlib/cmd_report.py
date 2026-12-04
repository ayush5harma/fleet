"""fleet report weekly: what each account used of each week, and what expired.

    fleet report weekly [--out FILE]

Reads state/quota-history.jsonl (one line per account per collect) and, for
every weekly or monthly window, finds the readings that belong to one week and
reports the used percentage at its reset. A week expiring with quota left is
the cost the pace policy exists to remove, so the unused share is set against
`expired_unused_target_percent`.
"""
import json
import os
import sys
from datetime import datetime, timezone

from fleetlib import common

SUMMARY = "weekly report: used and expired-unused per account and week"

# Readings of one window report a reset time that drifts by fractions of a
# second between fetches; a jump of more than this is a different week.
SAME_WEEK_SECONDS = 6 * 3600


def long_window(name):
    return name == "month" or name == "week" or name.startswith("week:")


def read_history():
    path = os.path.join(common.state_dir(), "quota-history.jsonl")
    lines = []
    try:
        with open(path, encoding="utf-8") as handle:
            for raw in handle:
                try:
                    value = json.loads(raw)
                except ValueError:
                    continue
                if isinstance(value, dict):
                    lines.append(value)
    except OSError:
        pass
    return lines


def weeks(lines):
    """{(tool, account, window): [week, ...]} with each week
    {"resets_at", "used", "last_read_at"}, oldest first. Used only grows inside
    a window, so the largest reading is the one nearest the reset."""
    readings = {}
    for line in lines:
        read_at = line.get("read_at")
        if not isinstance(read_at, (int, float)) or not isinstance(line.get("windows"), dict):
            continue
        for name, window in line["windows"].items():
            if not (long_window(name) and isinstance(window, dict)):
                continue
            used, resets = window.get("used"), window.get("resets_at")
            if isinstance(used, (int, float)) and isinstance(resets, (int, float)):
                readings.setdefault((line.get("tool"), line.get("account"), name), []).append((resets, read_at, used))
    grouped = {}
    for key, rows in readings.items():
        rows.sort()
        found = []
        for resets, read_at, used in rows:
            if found and resets - found[-1]["resets_at"] <= SAME_WEEK_SECONDS:
                week = found[-1]
                week["resets_at"] = max(week["resets_at"], resets)
                week["used"] = max(week["used"], used)
                week["last_read_at"] = max(week["last_read_at"], read_at)
            else:
                found.append({"resets_at": resets, "used": used, "last_read_at": read_at})
        grouped[key] = found
    return grouped


def stamp(epoch):
    return datetime.fromtimestamp(epoch, timezone.utc).strftime("%Y-%m-%d %H:%M")


def render(grouped, policy, now):
    target = policy["expired_unused_target_percent"]
    out = ["# Fleet quota, weekly", "",
           "Generated %s UTC. Target: at most %s%% of a week expiring unused. Used is the highest "
           "reading seen before the reset; the last reading says how close to the reset that was." % (stamp(now), target), ""]
    if not grouped:
        out += ["No readings recorded yet. `fleet quota collect` writes them.", ""]
        return "\n".join(out)
    accounts = sorted({(tool, account) for tool, account, _ in grouped}, key=lambda k: (str(k[0]), str(k[1])))
    for tool, account in accounts:
        out += ["## %s / %s" % (tool, account), "",
                "| Window | Week ends (UTC) | Used at reset | Expired unused | Last reading before | Against target |",
                "|---|---|---|---|---|---|"]
        finished = []
        for name in sorted(n for t, a, n in grouped if (t, a) == (tool, account)):
            for week in grouped[(tool, account, name)]:
                done = week["resets_at"] <= now
                unused = max(0.0, 100.0 - week["used"])
                if done:
                    finished.append(unused)
                    verdict = "over by %.0f points" % (unused - target) if unused > target else "within"
                    expired = "%.0f%%" % unused
                else:
                    verdict, expired = "week in progress", "-"
                gap = max(0.0, (week["resets_at"] - week["last_read_at"]) / 3600.0)
                out.append("| %s | %s | %.0f%% | %s | %.1f h | %s |" % (
                    name, stamp(week["resets_at"]), week["used"], expired, gap, verdict))
        if finished:
            over = sum(1 for u in finished if u > target)
            out += ["", "%d finished windows, %.1f%% expired unused on average, %d over target." % (
                len(finished), sum(finished) / len(finished), over)]
        out.append("")
    return "\n".join(out)


def main(argv):
    if not argv or argv[0] != "weekly":
        sys.stderr.write("usage: fleet report weekly [--out FILE]\n")
        return 2
    rest = argv[1:]
    out_path = None
    if rest[:1] == ["--out"] and len(rest) == 2:
        out_path = rest[1]
    elif rest:
        sys.stderr.write("usage: fleet report weekly [--out FILE]\n")
        return 2
    text = render(weeks(read_history()), common.policy(), common.now())
    if out_path:
        common.atomic_write_text(out_path, text + "\n", 0o644)
        print("fleet: wrote %s" % out_path)
    else:
        print(text)
    return 0
