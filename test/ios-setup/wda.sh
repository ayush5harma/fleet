#!/usr/bin/env bash
#
# Setting per-app notification controls through WebDriverAgent, against a
# Settings app that does not exist (fixtures/fake_wda.py). Every case here is
# something the first runs on a real phone got wrong on 2026-12-26: a tap that
# landed on a row's label, apps that were off being switched back on, a page
# read before its rows had drawn, and a change left without a record.
#
#   bash test/ios-setup/wda.sh
set -u
# shellcheck source-path=SCRIPTDIR source=fixtures/world.sh
. "$(dirname "${BASH_SOURCE[0]}")/fixtures/world.sh"

python3 - <<'EOF'
import copy
import json
import os
from harness import *
from fake_wda import FakeWda
from iossetup import settings

ALL = ("lock_screen", "notification_center", "banners", "sounds", "badges")


def screen(name, allow=True, **more):
    base = {"name": name, "allow": allow, "row": True, "by_id": True, "late": 0, "flat": False, "stuck": [],
            "controls": {k: True for k in ALL}}
    base.update(more)
    return base


world = {
    "com.example.chat": screen("Chat"),
    "com.example.shop": screen("Shop", late=3),
    "com.example.bank": screen("Bank", allow=False),
    "com.example.game": screen("Game"),
    "com.example.new": screen("Newcomer", row=False),
    "com.example.id": screen("Identity", controls={"badges": True}),
    "com.example.old": screen("Oldstyle", flat=True),
    "com.example.side": screen("Sideloaded", by_id=False),
    "com.example.twin1": screen("Twin", by_id=False),
    "com.example.twin2": screen("Twin", by_id=False),
    "com.example.jam": screen("Jammed", stuck=["sounds"]),
    "com.example.far": screen("Foreign", labels={k: "Autre " + k for k in ALL}),
}
profile_of = {"chat": "badges", "bank": "alerts", "game": "off"}
notes = {
    "enabled": True, "default": "keep",
    "profiles": {
        "alerts": {"allow": True},
        "badges": {"allow": True, "lock_screen": False, "notification_center": False, "banners": False,
                   "sounds": False, "badges": True},
        "quiet": {"allow": True, "lock_screen": False, "banners": False, "sounds": False, "badges": False},
        "off": {"allow": False},
    },
    "apps": {bundle: profile_of.get(bundle.rsplit(".", 1)[1], "quiet") for bundle in world},
}
seed(apps={bundle: app(entry["name"]) for bundle, entry in world.items()})
before_any = copy.deepcopy(world)
fake = FakeWda(world)
os.environ["IOS_SETUP_WDA_URL"] = fake.url
record = W / "state" / UDID / "notifications.json"


def controls_tapped():
    return [(b, i) for b, i in fake.taps if i.split(":")[0] in ("switch", "knob", "button")]


def run(dry=False, **how):
    dev, out = device(dry_run=dry)
    counts = settings.apply_plan(manifest({"settings": {"notifications": notes}}), dev, out, **how)
    return counts, out.out.getvalue()


# ── A dry run reads and changes nothing ─────────────────────────────────────
counts, text = run(dry=True)
# One more "would change" than the real run below: a switch that will not move cannot be known without a tap.
equal("a dry run counts what it would do",
      counts, {"apps": 12, "changed": 7, "already": 0, "left_off": 1, "no_pane": 1, "problems": 3})
equal("and taps no control", controls_tapped(), [])
equal("and leaves every app as it was", world, before_any)
check("and keeps no record", not record.exists())
check("it names what would change", "would Chat -> badges: banners, lock_screen, notification_center, sounds" in text, text)

# ── A real run ──────────────────────────────────────────────────────────────
fake.taps.clear()
counts, text = run()
equal("a real run counts what it did",
      counts, {"apps": 12, "changed": 6, "already": 0, "left_off": 1, "no_pane": 1, "problems": 4})
equal("badges only: every alert off, the badge kept",
      world["com.example.chat"]["controls"], dict.fromkeys(ALL, False) | {"badges": True})
equal("quiet leaves the control its profile does not name",
      world["com.example.shop"]["controls"], dict.fromkeys(ALL, False) | {"notification_center": True})
check("a page whose rows draw late is still read", "Shop -> quiet" in text, text)
equal("off switches the app off", world["com.example.game"]["allow"], False)
equal("an app that offers one control gets that one", world["com.example.id"]["controls"], {"badges": False})
equal("a switch with nothing inside is tapped itself",
      world["com.example.old"]["controls"]["sounds"], False)
equal("an app Settings does not open by identifier is reached from the Apps list",
      world["com.example.side"]["controls"]["banners"], False)

# What was measured on the phone: off is somebody's choice.
equal("an app that is off stays off", world["com.example.bank"], before_any["com.example.bank"])
check("and is named, with the way to switch it on",
      "left off, alerts: Bank" in text and "--turn-on" in text, text)

rows_tapped = [(b, i) for b, i in controls_tapped() if i.startswith("switch:") and not world[b]["flat"]]
equal("a row's label is never tapped, only the switch inside it", rows_tapped, [])
taps = controls_tapped()
equal("no control is tapped twice in a run", len(taps), len(set(taps)))
check("a switch that does not move is said so, with what did change",
      "Jammed (quiet): changed badges, banners, lock_screen; sounds stuck" in text, text)
check("two apps of one name are not guessed between", text.count("2 apps are named Twin") == 2, text)
check("a pane with none of the known controls points at the labels",
      "Foreign (quiet)" in text and "settings.automation.labels" in text, text)

kept = json.loads(record.read_text())
equal("each change is recorded with what it was before",
      kept["com.example.chat"]["before"], {"lock_screen": True, "notification_center": True, "banners": True, "sounds": True})
equal("switching an app off records that it was on", kept["com.example.game"]["before"], {"allow": True})
check("an app with a problem keeps its record of changes but is not marked done",
      kept["com.example.jam"]["before"] == {"lock_screen": True, "banners": True, "badges": True}
      and "want" not in kept["com.example.jam"], kept["com.example.jam"])
check("an app left off is marked so", kept["com.example.bank"].get("left_off") is True, kept["com.example.bank"])
check("an app that was not reached has no record", "com.example.twin1" not in kept and "com.example.new" not in kept)

# ── The next run visits only what is not settled ────────────────────────────
counts, text = run()
equal("a second run visits the unsettled apps only", (counts["apps"], counts["changed"], counts["problems"]), (5, 0, 4))
equal("and an app that has not asked yet is looked at again", counts["no_pane"], 1)

# ── Switching on is asked for, never assumed ────────────────────────────────
counts, text = run(only=["Bank"], turn_on=True)
equal("with --turn-on an app that was off is switched on", (world["com.example.bank"]["allow"], counts["changed"]), (True, 1))
equal("and the record says it was off", json.loads(record.read_text())["com.example.bank"]["before"], {"allow": False})
notes["turn_on"] = True
world["com.example.bank"]["allow"] = False
counts, text = run(only=["Bank"], everything=True)
equal("the manifest can say the same as the flag", world["com.example.bank"]["allow"], True)
notes["turn_on"] = False

# ── An element that goes stale half way ─────────────────────────────────────
world["com.example.again"] = screen("Again")
notes["apps"]["com.example.again"] = "quiet"
seed(apps={bundle: app(entry["name"]) for bundle, entry in world.items()})
fake.taps.clear()
fake.fail_click_in = 3  # the row, then lock_screen, then this one
counts, text = run(only=["Again"])
equal("a refused tap is tried again on a fresh page", (counts["changed"], counts["problems"]), (1, 0))
equal("and the app ends as its profile says",
      world["com.example.again"]["controls"], dict.fromkeys(ALL, False) | {"notification_center": True})
equal("the change made before the refusal is still on record",
      json.loads(record.read_text())["com.example.again"]["before"],
      {"lock_screen": True, "banners": True, "sounds": True, "badges": True})
taps = controls_tapped()
equal("and nothing was tapped twice for it", len(taps), len(set(taps)))

# ── A page that is still drawing, and a cold start that stops short ─────────
world["com.example.cold"] = screen("Coldstart", by_id="second")
notes["apps"]["com.example.cold"] = "quiet"
seed(apps={bundle: app(entry["name"]) for bundle, entry in world.items()})
fake.refuse_finds = 2
counts, text = run(only=["Coldstart"])
equal("a search refused while the page draws is asked again, and Settings is asked twice for an app it knows",
      (counts["changed"], counts["problems"], world["com.example.cold"]["controls"]["sounds"]), (1, 0, False))

# ── A page titled with the bundle's other name ──────────────────────────────
world["com.example.alias"] = screen("Metro", title="Today")
world["com.example.liar"] = screen("Honest", title="Somebody Else")
notes["apps"]["com.example.alias"] = notes["apps"]["com.example.liar"] = "quiet"
canned_apps = {bundle: app(entry["name"]) for bundle, entry in world.items()}
canned_apps["com.example.alias"]["CFBundleName"] = "Today"
seed(apps=canned_apps)
counts, text = run(only=["Metro", "Honest"])
equal("a page titled with the app's other name is its page",
      (world["com.example.alias"]["controls"]["sounds"], counts["changed"]), (False, 1))
check("a page with a title that is none of the app's names is left alone",
      world["com.example.liar"]["controls"]["sounds"] is True and "Settings opened `Somebody Else`, not Honest" in text, text)
before_any["com.example.alias"] = screen("Metro", title="Today")
before_any["com.example.liar"] = screen("Honest", title="Somebody Else")
before_any["com.example.again"] = screen("Again")
before_any["com.example.cold"] = screen("Coldstart", by_id="second")

# ── Undo ────────────────────────────────────────────────────────────────────
dev, out = device(dry_run=True)
snapshot = copy.deepcopy(world)
counts = settings.undo(manifest({"settings": {"notifications": notes}}), dev, out)
check("a dry run of undo names what it would put back and changes nothing",
      counts["changed"] == 11 and world == snapshot and "would Chat: put back" in out.out.getvalue(), (counts, out.out.getvalue()))
dev, out = device()
counts = settings.undo(manifest({"settings": {"notifications": notes}}), dev, out, only=["Chat"])
equal("undo can be asked for one app", (counts["changed"], world["com.example.chat"]), (1, before_any["com.example.chat"]))
dev, out = device()
counts = settings.undo(manifest({"settings": {"notifications": notes}}), dev, out)
equal("undo puts every changed control back", (counts["changed"], counts["problems"]), (10, 0))
for bundle in before_any:
    equal(f"{world[bundle]['name']} is as it was before any run", world[bundle], before_any[bundle])
equal("and the record of changes is spent", [b for b, e in json.loads(record.read_text()).items() if e.get("before")], [])
dev, out = device()
counts = settings.undo(manifest({"settings": {"notifications": notes}}), dev, out)
check("with nothing on record, undo says so", counts["apps"] == 0 and "nothing to put back" in out.out.getvalue())

# ── What stops a run before it starts ───────────────────────────────────────
fake.locked = True
fake.taps.clear()
counts, text = run(everything=True)
check("a locked device is asked to be unlocked, and nothing is tapped",
      counts["problems"] == counts["apps"] > 0 and "unlock the device" in text and fake.taps == [], text)
fake.locked = False

asked = fake.requests
os.environ["IOS_SETUP_WDA_URL"] = "http://wda.example.com:8100"
counts, text = run(everything=True)
check("an address that is not this Mac's own is refused",
      counts["problems"] == counts["apps"] > 0 and "IOS_SETUP_WDA_URL must look like" in text, text)
equal("and nothing is sent anywhere", fake.requests, asked)
check("a proxy named in the environment was never in the way", os.environ.get("http_proxy", "").endswith(":9"))
equal("nothing was started on the device by any of this", changes(), [])
fake.close()
done()
EOF
