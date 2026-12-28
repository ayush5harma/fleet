#!/usr/bin/env bash
#
# The checklist, what stays on it, and which notification profile each app
# gets and why. No screen is touched: that part needs a WebDriverAgent.
#
#   bash test/ios-setup/settings.sh
set -u
# shellcheck source-path=SCRIPTDIR source=fixtures/world.sh
. "$(dirname "${BASH_SOURCE[0]}")/fixtures/world.sh"

python3 - <<'EOF'
import json
import time
from harness import *
from iossetup import settings

extra = SETUP / "mine.json"
SETUP.mkdir(exist_ok=True)
extra.write_text(json.dumps({"format": "ios-setup-checklist", "groups": [{"id": "house", "title": "House rules"},
                                                                          {"id": "drop", "title": "Dropped"}],
    "items": [
        {"id": "a", "title": "A", "group": "house"},
        {"id": "b", "title": "B", "group": "house"},
        {"id": "pad", "title": "Pad only", "group": "house", "devices": ["ipad"]},
        {"id": "gone", "title": "In a skipped group", "group": "drop"},
        {"id": "enc", "title": "Encrypt", "group": "house", "probe": "backup_encrypted"},
        {"id": "a", "title": "A again", "group": "house"},
    ]}))
policy = {"builtin_checklist": False, "checklists": ["mine.json"], "skip": ["b", "drop"],
          "extra": [{"id": "x", "title": "Extra", "devices": ["iphone"]}]}
seed(encrypted=False)
dev, out = device()
m = manifest({"settings": policy})
ids = lambda items: [i["id"] for i in items]
equal("skip by id and by group, one of each id, by device class",
      ids(settings.load_checklist(m, "iphone")), ["a", "enc", "x"])
equal("an iPad sees its own items", ids(settings.load_checklist(m, "ipad")), ["a", "pad", "enc"])
equal("a group has its title, and an item without one is Other",
      [i["group_title"] for i in settings.load_checklist(m, "iphone")], ["House rules", "House rules", "Other"])
builtin = ids(settings.load_checklist(manifest({"settings": {"skip": ["security"]}}), "iphone"))
check("the shipped checklist loads, and skips a whole group of it",
      "face-id" in builtin and "find-my" not in builtin, builtin[:8])
refuses("an item without a title", lambda: settings.load_checklist(
    manifest({"settings": {"builtin_checklist": False, "extra": [{"id": "n"}]}}), "iphone"), "title")

m = manifest({"settings": policy})
equal("everything is open at first", ids(settings.pending(m, dev)), ["a", "enc", "x"])
settings.mark(dev, "a", "done")
settings.mark(dev, "x", "skipped")
equal("done and skipped leave the list", ids(settings.pending(m, dev)), ["enc"])
equal("they are recorded per device with a date",
      sorted(json.loads((W / "state" / UDID / "checklist.json").read_text())["a"]), ["on", "state"])
settings.mark(dev, "enc", "done")
left = settings.pending(m, dev)
equal("what the device says wins over what was recorded", [(i["id"], i.get("measured")) for i in left], [("enc", True)])
settings.mark(dev, "a", None)
equal("reopen puts it back", ids(settings.pending(m, dev)), ["a", "enc"])
seed(encrypted=True)
dev, out = device()
settings.mark(dev, "enc", None)
equal("an item the device answers itself needs no mark", ids(settings.pending(m, dev)), ["a"])
(W / "state" / UDID / "checklist.json").write_text("{ half")
equal("a damaged state file means nothing is marked", ids(settings.pending(m, dev)), ["a", "x"])

# Walking the list in a dry run shows it and records nothing.
import builtins
builtins.input = lambda *_: "d"
before = ids(settings.pending(m, dev))
dry, out = device(dry_run=True, out=ui(interactive=True))
settings.show_checklist(m, dry, out, walk=True)
equal("checklist --walk records nothing in a dry run", ids(settings.pending(m, dev)), before)
live, out = device(out=ui(interactive=True))
settings.show_checklist(m, live, out, walk=True)
equal("and records the answers otherwise", ids(settings.pending(m, dev)), [])

# ── Backups: iCloud, or a computer backup of the last 30 days ───────────────
def ago(days):
    return int(time.time() - 978307200 - days * 86400)  # lockdown counts from 2001


def day(stamp):
    return time.strftime("%Y-%m-%d", time.localtime(stamp + 978307200))


def backups(**how):
    seed(**how)
    dev, out = device()
    settings.run(manifest({}), dev, out)
    said = " ".join(line for line in out.out.getvalue().splitlines() if "backup" in line.lower() or "backed" in line.lower())
    open_ = "icloud-backup" in [i["id"] for i in settings.pending(manifest({}), dev)]
    return said, out.warnings, open_


said, warned, open_ = backups(icloud=True)
check("iCloud Backup on is enough", "backed up: iCloud Backup is on" in said and not warned and not open_, (said, warned))
recent = ago(2)
said, warned, open_ = backups(icloud=False, computer_backup=recent)
check("so is a recent computer backup, named with its date",
      f"backed up: last computer backup {day(recent)}" in said and not warned, (said, warned))
check("which answers the checklist item", not open_)
old = ago(31)
said, warned, open_ = backups(icloud=False, computer_backup=old)
check("an older one is warned about, with its date and both ways to make one", len(warned) == 1
      and day(old) in warned[0] and 0 <= warned[0].find("ios-setup backup") < warned[0].find("iCloud Backup in"), warned)
check("and the item stays open", open_)
said, warned, open_ = backups(icloud=False, computer_backup=ago(-400))
check("a date in the future, from a wrong clock, is not a recent backup", len(warned) == 1 and open_, (said, warned))
said, warned, open_ = backups(icloud=False)
check("a device no computer has backed up says never", len(warned) == 1 and "never" in warned[0] and open_, warned)

# ── Notification profiles ───────────────────────────────────────────────────
names = ["declared", "listed", "docked", "finance", "odd", "unknown", "cached-none"]
installed = {f"com.example.{n}": app(n) for n in names}
installed["com.apple.docked"] = app("sysdock", kind="System")
installed["com.apple.other"] = app("sysother", kind="System")
in_folder = ["com.example.declared", "com.example.listed", "com.example.docked", "com.apple.docked"]
seed(apps=installed, icon=[[{"listType": "folder", "displayName": "Chat", "iconLists": [in_folder]}], []])
dev, out = device()
(W / "state").mkdir(exist_ok=True)
(W / "state" / "store-lookup.json").write_text(json.dumps(
    {f"us:com.example.{n}": {"genre": g} for n, g in
     (("declared", "Finance"), ("listed", "Finance"), ("docked", "Finance"), ("finance", "Finance"),
      ("odd", "Weather Control"))} | {"us:com.example.cached-none": None}))
profiles = {n: {"allow": True, "badges": n == "b"} for n in ("n", "l", "b", "f", "d")}
notes = {"default": "d", "dock_folders": "b", "profiles": profiles, "categories": {"Finance": "f"},
         "apps": {"com.example.declared": "l", "com.example.listed": "l"}}
wanted = {"Declared": {"bundle_id": "com.example.declared", "notify": "n"}}
m = manifest({"apps": wanted, "settings": {"notifications": notes}})
rows = {r["bundle_id"].rsplit(".", 1)[1] + ("/sys" if r["bundle_id"].startswith("com.apple") else ""):
        r for r in settings.plan(m, dev)}
equal("notify, then listed, then Dock folder, then category, then default",
      {k: v["profile"] for k, v in rows.items()},
      {"declared": "n", "listed": "l", "docked": "b", "finance": "f", "odd": "d", "unknown": "d",
       "cached-none": "d", "docked/sys": "b"})
equal("each row says why", [rows[k]["why"] for k in ("declared", "listed", "docked", "finance", "odd", "unknown")],
      ["set on the app in the manifest", "named in settings.notifications.apps", "it sits in a folder in the Dock",
       "App Store category Finance", "no rule for Weather Control", "not on the App Store"])
equal("and carries the switches its profile wants", rows["docked"]["want"], {"allow": True, "badges": True})
check("a system app with no rule is left alone", "other/sys" not in rows)
out = ui()
settings.show_plan(list(rows.values()), out)
check("the plan prints by profile", "==> d (3)" in out.out.getvalue(), out.out.getvalue())

notes["dock_folders"] = None
rows = {r["bundle_id"]: r["profile"] for r in settings.plan(manifest({"settings": {"notifications": notes}}), dev)}
equal("with no Dock-folder rule the category decides, and system apps drop out",
      (rows["com.example.docked"], "com.apple.docked" in rows), ("f", False))
notes["default"] = "keep"
rows = {r["bundle_id"]: r for r in settings.plan(manifest({"settings": {"notifications": notes}}), dev)}
equal("keep needs no definition and wants nothing", (rows["com.example.unknown"]["profile"], rows["com.example.unknown"]["want"]),
      ("keep", {}))
notes["apps"]["com.example.listed"] = "nonesuch"
refuses("an undefined profile name is an error naming it",
        lambda: settings.plan(manifest({"settings": {"notifications": notes}}), dev), "nonesuch", "com.example.listed")

# Without a WebDriverAgent the pass is a to-do, and nothing is started.
notes["apps"]["com.example.listed"] = "l"
for dry in (True, False):
    dev, out = device(dry_run=dry)
    clear_calls()
    counts = settings.apply_plan(manifest({"settings": {"notifications": notes}}), dev, out)
    check(f"with no WebDriverAgent the apps are left to the person (dry={dry})",
          counts["problems"] == counts["apps"] > 0 and "WebDriverAgent is not available" in out.out.getvalue(), counts)
    equal("and nothing is started on the device", changes(), [])
done()
EOF
