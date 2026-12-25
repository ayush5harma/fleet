#!/usr/bin/env bash
#
# The Home Screen: a canned icon state read into a file, and the write built
# back from it. A wrong write moves a person's apps and deletes widgets for
# good, so each rule in layout.py's header has a case here.
#
#   bash test/ios-setup/layout.sh
set -u
# shellcheck source-path=SCRIPTDIR source=fixtures/world.sh
. "$(dirname "${BASH_SOURCE[0]}")/fixtures/world.sh"

python3 - <<'EOF'
import copy, json
from harness import *
from iossetup import layout

def icon(bundle):
    return {"bundleIdentifier": bundle, "displayIdentifier": bundle, "displayName": bundle,
            "iconModDate": "2026-01-01", "bundleVersion": "7"}

widget = {"iconType": "custom", "elementType": "widget", "gridSize": "medium", "bundleIdentifier": "com.example.wid.ext",
          "containerBundleIdentifier": "com.example.wid", "widgetIdentifier": "Today",
          "userSelectedElementIdentifier": "element-1"}
stack = {"iconType": "custom", "gridSize": "small", "userSelectedElementIdentifier": "element-2", "elements": [
    {"containerBundleIdentifier": "com.example.wid", "bundleIdentifier": "com.example.wid.ext", "widgetIdentifier": "A"},
    {"containerBundleIdentifier": "com.example.other", "bundleIdentifier": "com.example.other.ext", "widgetIdentifier": "B"}]}
folder = {"listType": "folder", "displayName": "Work", "iconLists": [[icon("com.example.doc"), icon("com.example.sheet")]]}
STATE = [
    [icon("com.apple.mobilesafari"), folder],
    [icon("com.example.a"), widget, icon("com.example.b")],
    [stack, "com.example.c"],
]
installed = {b: app(b) for b in ("com.example.a", "com.example.b", "com.example.c", "com.example.doc",
                                 "com.example.sheet", "com.example.library", "com.example.wid")}
installed["com.apple.mobilesafari"] = app("Safari", kind="System")
installed["com.apple.tips"] = app("Tips", kind="System")
installed["com.apple.internal"] = app("Internal", kind="Hidden")

filed = layout.to_file(STATE)
equal("the Dock is apps and a named folder", filed["dock"], [
    "com.apple.mobilesafari", {"folder": "Work", "pages": [["com.example.doc", "com.example.sheet"]]}])
equal("a page with a widget", filed["pages"][0], [
    "com.example.a",
    {"widget": {"app": "com.example.wid", "extension": "com.example.wid.ext", "kind": "Today", "size": "medium"}},
    "com.example.b"])
equal("a page with a stack", filed["pages"][1][0], {"stack": {"size": "small", "widgets": [
    {"app": "com.example.wid", "extension": "com.example.wid.ext", "kind": "A"},
    {"app": "com.example.other", "extension": "com.example.other.ext", "kind": "B"}]}})

plan = layout.build_plan(filed, STATE, installed, "iphone")
equal("the payload is the dictionary form, never the list", sorted(plan.payload), ["buttonBar", "iconLists", "ignored"])
equal("ignored is every installed User or System app not placed", plan.payload["ignored"],
      ["com.apple.tips", "com.example.library", "com.example.wid"])
check("an unchanged layout says so", plan.unchanged, plan.target)
equal("an unchanged layout has no problems, skips or missing widgets",
      (plan.problems, plan.skipped_apps, plan.missing_widgets, plan.kept_widgets), ([], [], [], []))
sent_widget = plan.payload["iconLists"][0][1]
sent_stack = plan.payload["iconLists"][1][0]
equal("a single widget gets uniqueIdentifier from its selected element", sent_widget.get("uniqueIdentifier"), "element-1")
check("a stack does not", "uniqueIdentifier" not in sent_stack, sent_stack)
check("volatile keys are never sent", "iconModDate" not in json.dumps(plan.payload) and "bundleVersion" not in json.dumps(plan.payload))
equal("a folder goes out as listType folder", plan.payload["buttonBar"][1]["listType"], "folder")
check("building a plan does not alter the state it read", "uniqueIdentifier" not in widget)

typed = copy.deepcopy(STATE)
typed[0][1]["iconType"] = "folder"
sent = layout.build_plan(layout.to_file(typed), typed, installed, "iphone").payload["buttonBar"][1]
check("a folder read with iconType folder is not sent with it (iOS drops it)", sent.get("iconType") != "folder", sent)

# ── Apps and widgets that are not where the file says ───────────────────────
want = copy.deepcopy(filed)
want["pages"][0].insert(0, "com.example.gone")
plan = layout.build_plan(want, STATE, installed, "iphone")
equal("an app named but not installed is skipped", plan.skipped_apps, ["com.example.gone"])
check("and is in neither the pages nor ignored", "com.example.gone" not in json.dumps(plan.payload))

want = copy.deepcopy(filed)
want["pages"][0].append({"widget": {"app": "com.example.new", "extension": "com.example.new.ext",
                                    "kind": "Ghost", "size": "large"}})
plan = layout.build_plan(want, STATE, installed, "iphone")
check("a widget the device does not have is reported", len(plan.missing_widgets) == 1 and "Ghost" in plan.missing_widgets[0],
      plan.missing_widgets)
check("and is not sent", "Ghost" not in json.dumps(plan.payload))
made = layout.build_plan(want, STATE, installed, "iphone", create_widgets=True)
check("unless create_widgets asks for it", "Ghost" in json.dumps(made.payload) and not made.missing_widgets)

want = copy.deepcopy(filed)
del want["pages"][0][1]
plan = layout.build_plan(want, STATE, installed, "iphone")
last = plan.payload["iconLists"][-1]
equal("a widget the file does not name is kept, on a last page of its own",
      (len(plan.payload["iconLists"]), [w.get("widgetIdentifier") for w in last]), (3, ["Today"]))
equal("and is said", len(plan.kept_widgets), 1)
check("that write is a change", not plan.unchanged)

full = copy.deepcopy(filed)
full["dock"] += ["com.example.a", "com.example.b", "com.example.c"]
full["pages"] = []
check("a fifth Dock item on an iPhone is a problem",
      any("Dock" in p for p in layout.build_plan(full, STATE, installed, "iphone").problems))
equal("an iPad's Dock takes it", layout.build_plan(full, STATE, installed, "ipad").problems, [])
twice = copy.deepcopy(filed)
twice["pages"].append(["com.example.a"])
check("an app placed twice is a problem", any("more than once" in p for p in layout.build_plan(twice, STATE, installed, "iphone").problems))
many = copy.deepcopy(filed)
many["pages"] = [[b] for b in ("com.example.a", "com.example.b", "com.example.c", "com.example.doc")]
for i in range(12):
    installed[f"com.example.p{i}"] = app(str(i))
    many["pages"].append([f"com.example.p{i}"])
check("more pages than iOS keeps is a problem", any("pages" in p for p in layout.build_plan(many, STATE, installed, "iphone").problems))

clip = {"displayIdentifier": "clip-1", "bundleIdentifier": "com.apple.webapp", "webClipURL": "https://example.com"}
with_clip = copy.deepcopy(STATE) + [[clip]]
plan = layout.build_plan(filed, with_clip, installed, "iphone")
check("a web clip that is not placed is named in ignored", "clip-1" in plan.payload["ignored"], plan.payload["ignored"])

# ── Against the stubbed device ──────────────────────────────────────────────
seed(apps=installed, icon=STATE)
want = copy.deepcopy(filed)
want["pages"][0].reverse()

dev, out = device(dry_run=True)
clear_calls()
check("a dry run reports what it would write", layout.apply(dev, want, out) and "would write the Home Screen" in out.out.getvalue())
equal("and sends nothing", changes(), [])
check("and saves no snapshot", not (W / "state" / UDID).exists())

dev, out = device()
clear_calls()
check("without a yes nothing is written", not layout.apply(dev, want, out, settle=0))
equal("nothing is sent without it", changes(), [])

clear_calls()
check("a confirmed write ends with the device as asked", layout.apply(dev, want, out, assume_yes=True, settle=0),
      out.out.getvalue())
sent = json.loads((STUB / "helper-set-icon-state.json").read_text())
equal("the helper got the dictionary form for this device",
      (sent["udid"], sorted(sent["payload"])), (UDID, ["buttonBar", "iconLists", "ignored"]))
equal("the helper's command line holds only its command",
      [c["argv"][1:] for c in calls("helper-python")], [["set-icon-state"]])
snapshots = list((W / "state" / UDID / "layout-snapshots").glob("*.json"))
equal("the layout as it was is saved first", len(snapshots), 1)
equal("the snapshot is the layout before the write", layout.load_file(snapshots[0])["pages"], filed["pages"])
check("restoring the snapshot puts it back", layout.apply(dev, layout.load_file(snapshots[0]), out, assume_yes=True, settle=0)
      and layout.to_file(dev.icon_state())["pages"] == filed["pages"])

(W / "bad.json").write_text("{}")
refuses("a file that is not a layout", lambda: layout.load_file(W / "bad.json"), "not a layout file")
done()
EOF
