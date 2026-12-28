"""Settings: the part no file can restore.

Three tiers, in order of how much they can be trusted:

  1. what the device reports over USB is checked and stated (backup
     encryption, iCloud Backup, free storage);
  2. per-app notification and background settings are set through
     WebDriverAgent when it is installed, one app at a time, reading every
     control before and after touching it;
  3. everything else is a checklist: what to set, where, and why, remembered
     per device so a second run asks only about what is left.

The per-app pass was built against a real pane, not from memory: on iOS 27.4
(iPhone, English, 2026-12-25) `App-prefs:<bundle id>` opens the app's own
page in Settings; an app that has never asked to notify has no Notifications
row there; the pane's controls are the switches "Allow Notifications",
"Sounds" and "Badges" and the buttons "Allow on Lock Screen", "Allow in
Notification Center" and "Allow as Banner", each with value 1 or 0. The
`prefs:` scheme and `App-prefs:root=NOTIFICATIONS_ID` do not reach it. The
labels are data (settings.automation.labels), because another language or a
later iOS will spell them differently.
"""
from __future__ import annotations

import time
from pathlib import Path
from typing import Any, Dict, List, Optional, Tuple

from . import layout as layout_mod
from . import records
from .apps import Store
from .device import Device
from .manifest import Manifest
from .util import SetupError, Ui, expand, read_json, state_dir, variables, write_json
from .wda import INSTALL_HINT, SETTINGS, Wda, WdaError

SWITCH = ("XCUIElementTypeSwitch",)
BUTTON = ("XCUIElementTypeButton",)
# key -> (default label, element kinds, which page it is on)
CONTROLS: Dict[str, Tuple[str, Tuple[str, ...], str]] = {
    "background_refresh": ("Background App Refresh", SWITCH, "app"),
    "live_activities": ("Live Activities", SWITCH, "app"),
    "allow": ("Allow Notifications", SWITCH, "notifications"),
    "lock_screen": ("Allow on Lock Screen", BUTTON, "notifications"),
    "notification_center": ("Allow in Notification Center", BUTTON, "notifications"),
    "banners": ("Allow as Banner", BUTTON, "notifications"),
    "sounds": ("Sounds", SWITCH, "notifications"),
    "badges": ("Badges", SWITCH, "notifications"),
    "show_on_mac": ("Show on Mac", SWITCH, "notifications"),
}
NOTIFICATIONS_ROW = "Notifications"


# ── What the device says for itself ─────────────────────────────────────────
# A computer backup older than this no longer stands in for iCloud's.
BACKUP_FRESH_DAYS = 30
APPLE_EPOCH = 978307200  # 2001-01-01 UTC, which the device counts its date from


def probes(device: Device) -> Dict[str, Any]:
    from . import backup
    facts = backup.status(device)
    space = device.free_space()
    icloud = facts["icloud"] if isinstance(facts["icloud"], bool) else None
    last = facts.get("last_computer_backup")
    at = APPLE_EPOCH + last if isinstance(last, (int, float)) else None
    recent = at is not None and 0 <= time.time() - at < BACKUP_FRESH_DAYS * 86400
    return {
        "backup_encrypted": facts["encrypted"],
        "icloud_backup": icloud,
        "computer_backup_at": at,
        # Either will do: some people back up to a Mac on purpose.
        "backed_up": True if icloud or recent else False if icloud is False else None,
        "storage_headroom": (space["free"] / space["total"] >= 0.10) if space else None,
    }


# ── The checklist ───────────────────────────────────────────────────────────
def load_checklist(manifest: Manifest, device_class: str, env=None) -> List[Dict[str, Any]]:
    options = manifest["settings"]
    values = variables(manifest.folder, env)
    items: List[Dict[str, Any]] = []
    groups: Dict[str, str] = {}
    files = [Path(__file__).resolve().parents[3] / "ios-checklist.json"] if options.get("builtin_checklist", True) else []
    files += [expand(f, values, manifest.folder) for f in options.get("checklists", [])]
    for path in files:
        if not path.is_file():
            continue
        data = read_json(path)
        if not isinstance(data, dict) or data.get("format") != "ios-setup-checklist":
            raise SetupError(f"{path} is not a checklist file")
        groups.update({g["id"]: g["title"] for g in data.get("groups", [])})
        items += data.get("items", [])
    items += options.get("extra", [])
    skip = set(options.get("skip", []))
    seen, out = set(), []
    for item in items:
        if not isinstance(item, dict) or not item.get("id") or not item.get("title"):
            raise SetupError("a checklist item needs `id` and `title`")
        if item["id"] in seen or item["id"] in skip or item.get("group") in skip:
            continue
        devices = item.get("devices")
        if devices and device_class not in devices:
            continue
        seen.add(item["id"])
        out.append(dict(item, group_title=groups.get(item.get("group", ""), item.get("group", "Other"))))
    return out


def _state_path(device: Device, name: str, env=None) -> Path:
    return state_dir(env) / device.udid / name


def checklist_state(device: Device, env=None) -> Dict[str, Any]:
    if device.ignore_records:
        return {}
    path = _state_path(device, "checklist.json", env)
    try:
        data = read_json(path) if path.is_file() else {}
    except SetupError:
        data = {}
    return data if isinstance(data, dict) else {}


def mark(device: Device, item_id: str, value: Optional[str], env=None) -> None:
    state = checklist_state(device, env)
    if value is None:
        state.pop(item_id, None)
    else:
        state[item_id] = {"state": value, "on": time.strftime("%Y-%m-%d")}
    write_json(_state_path(device, "checklist.json", env), state)


def pending(manifest: Manifest, device: Device, env=None) -> List[Dict[str, Any]]:
    """Items still open. One the device can answer for itself is settled by
    asking the device, whatever was recorded."""
    state = checklist_state(device, env)
    facts: Optional[Dict[str, Any]] = None
    out = []
    for item in load_checklist(manifest, device.klass, env):
        if item.get("probe"):
            facts = facts if facts is not None else probes(device)
            answer = facts.get(item["probe"])
            if answer is True:
                continue
            if answer is False:
                out.append(dict(item, measured=True))
                continue
        if item["id"] not in state:
            out.append(item)
    return out


def show_checklist(manifest: Manifest, device: Device, ui: Ui, env=None, walk: bool = False) -> int:
    items = pending(manifest, device, env)
    group = None
    for item in items:
        if item["group_title"] != group:
            group = item["group_title"]
            ui.stage(group)
        note = " (the device reports this is not set)" if item.get("measured") else ""
        ui.todo(f"{item['title']}{note}  [{item['id']}]")
        if item.get("where"):
            ui.info(f"where: {item['where']}")
        if item.get("why"):
            ui.info(f"why: {item['why']}")
        if item.get("sync") == "icloud":
            ui.info("syncs through iCloud: check that it arrived before setting it again")
        if walk and ui.interactive and not item.get("measured") and not device.runner.dry_run:
            answer = input("        done, skip or later? [d/s/L] ").strip().lower()
            if answer.startswith("d"):
                mark(device, item["id"], "done", env)
            elif answer.startswith("s"):
                mark(device, item["id"], "skipped", env)
    return len(items)


# ── Per-app notification policy ─────────────────────────────────────────────
def dock_folder_apps(state: List[Any]) -> List[str]:
    found: List[str] = []
    for item in layout_mod.to_file(state)["dock"]:
        if isinstance(item, dict) and "folder" in item:
            for page in item["pages"]:
                found += layout_mod.bundle_ids(page)
    return found


def plan(manifest: Manifest, device: Device, env=None) -> List[Dict[str, Any]]:
    """Which profile each app gets, and why. No screen is touched."""
    policy = manifest["settings"]["notifications"]
    profiles = policy.get("profiles", {})
    in_dock_folder = set(dock_folder_apps(device.icon_state())) if policy.get("dock_folders") else set()
    store = Store(manifest["appstore"].get("country", "us"), env)
    by_bundle = {}
    for entry in manifest.apps.values():
        bundle = entry.get("bundle_id")
        if not bundle and entry.get("notify") and entry.get("id"):
            bundle = (store.lookup(app_id=entry["id"]) or {}).get("bundle_id")
        if bundle:
            by_bundle[bundle] = entry
    rows = []
    apps = device.apps()
    for bundle, app in sorted(apps.items(), key=lambda kv: str(kv[1].get("CFBundleDisplayName") or kv[0]).lower()):
        system = app.get("ApplicationType") != "User"
        explicit = policy.get("apps", {}).get(bundle)
        declared = (by_bundle.get(bundle) or {}).get("notify")
        if system and not (explicit or declared or bundle in in_dock_folder):
            continue
        genre = None
        if declared:
            name, why = declared, "set on the app in the manifest"
        elif explicit:
            name, why = explicit, "named in settings.notifications.apps"
        elif bundle in in_dock_folder:
            name, why = policy["dock_folders"], "it sits in a folder in the Dock"
        else:
            found = None if system else store.lookup(bundle_id=bundle)
            genre = (found or {}).get("genre")
            if genre and genre in policy.get("categories", {}):
                name, why = policy["categories"][genre], f"App Store category {genre}"
            else:
                name, why = policy.get("default", "keep"), ("no rule for " + genre if genre else "not on the App Store")
        if name not in profiles and name != "keep":
            raise SetupError(f"notification profile `{name}` (for {bundle}) is not defined in settings.notifications.profiles")
        rows.append({"bundle_id": bundle, "name": str(app.get("CFBundleDisplayName") or app.get("CFBundleName") or bundle).strip("\u200e "),
                     "titles": _app_titles(app, bundle),
                     "profile": name, "why": why, "genre": genre, "want": dict(profiles.get(name, {}))})
    store.save()
    return rows


def show_plan(rows: List[Dict[str, Any]], ui: Ui) -> None:
    by_profile: Dict[str, List[Dict[str, Any]]] = {}
    for row in rows:
        by_profile.setdefault(row["profile"], []).append(row)
    for name in sorted(by_profile):
        ui.stage(f"{name} ({len(by_profile[name])})")
        for row in by_profile[name]:
            ui.info(f"{row['name']}: {row['why']}")


def _wait(wda: Wda, predicate: str, timeout: float = 4.0) -> List[str]:
    deadline = time.monotonic() + timeout
    while True:
        found = wda.find(predicate)
        if found or time.monotonic() >= deadline:
            return found
        time.sleep(0.3)


def _notifications_row(wda: Wda, row_label: str) -> List[str]:
    """The Notifications row of an app's page. An app that never asked to
    notify has none, and that is believed only once the page has stopped
    growing: Settings draws an app's page in steps, and a read made as soon as
    the title showed found no rows on a page that had one (measured
    2026-12-26)."""
    predicate = (f"type == 'XCUIElementTypeButton' AND (label == {wda.quote(row_label)} "
                 f"OR label BEGINSWITH {wda.quote(row_label + ',')})")
    counts: List[int] = []
    deadline = time.monotonic() + 6.0
    while True:
        rows = wda.find(predicate)
        if rows:
            return rows
        counts.append(len(wda.find("type == 'XCUIElementTypeButton'")))
        settled = len(counts) >= 3 and counts[-1] > 1 and counts[-1] == counts[-2] == counts[-3]
        if settled or time.monotonic() >= deadline:
            return []
        time.sleep(0.4)


def _app_name(app: Dict[str, Any], bundle: str) -> str:
    return str(app.get("CFBundleDisplayName") or app.get("CFBundleName") or bundle).strip("\u200e ")


def _app_titles(app: Dict[str, Any], bundle: str) -> List[str]:
    """The names Settings may put on an app's page. It is usually the name
    under the icon, but for some apps it is the bundle's other name (an app
    shown as one name on the Home Screen opened a page titled with its
    CFBundleName, 2026-12-26)."""
    names = [_app_name(app, bundle), str(app.get("CFBundleName") or "").strip("\u200e ")]
    return [n for n in dict.fromkeys(names) if n]


PROBLEMS = ("unreadable", "stuck")


def apply_app(wda: Wda, row: Dict[str, Any], labels: Dict[str, str], dry_run: bool, turn_on: bool = False,
              outcome: Optional[Dict[str, str]] = None) -> Dict[str, str]:
    """Bring one app to what `row["want"]` names. Fills and returns control ->
    outcome: `already`, `changed`, `would`, `left off`, `not offered`,
    `unreadable`, `stuck`, or a sentence that starts with `skipped` or `none`.
    The caller's `outcome` is filled as it goes, so what was changed is known
    even when WebDriverAgent fails half way."""
    want = row["want"]
    outcome = {} if outcome is None else outcome
    titles = [t for t in dict.fromkeys([row["name"], *row.get("titles", [])]) if t]
    own_bar = "type == 'XCUIElementTypeNavigationBar' AND (" + " OR ".join(
        f"name ENDSWITH {wda.quote(t)}" for t in titles) + ")"
    wda.terminate(SETTINGS)
    wda.open_url("App-prefs:" + row["bundle_id"])
    # Wait for this app's own title: Settings shows a bar (its root's, or the
    # last page's) before it has finished opening the page that was asked for.
    bars = _wait(wda, own_bar, 6.0) or wda.find("type == 'XCUIElementTypeNavigationBar'")
    title = str(wda.attribute(bars[0], "name") or "").strip("\u200e ") if bars else ""
    apps_list = labels.get("apps_list") or "Apps"
    if title == apps_list and apps_list not in titles:
        # Settings, started cold with an address, sometimes stops at its Apps
        # list although it knows the app (GitHub, 2026-12-26). Asked again
        # while it is running, it goes there.
        wda.open_url("App-prefs:" + row["bundle_id"])
        bars = _wait(wda, own_bar, 4.0) or wda.find("type == 'XCUIElementTypeNavigationBar'")
        title = str(wda.attribute(bars[0], "name") or "").strip("\u200e ") if bars else ""
    # Settings answers an unknown bundle id with its Apps list, so the page
    # is trusted only when its title is one of this app's own names.
    if title not in titles and title == apps_list:
        # Settings does not open every app by its identifier (a sideloaded
        # one, measured 2026-12-26); from its Apps list the row is taken only
        # when exactly one carries the name.
        named = wda.find(f"type == 'XCUIElementTypeButton' AND label == {wda.quote(row['name'])}")
        if len(named) == 1:
            wda.show(named[0])
            wda.click(named[0])
            bars = _wait(wda, own_bar, 5.0)
            title = str(wda.attribute(bars[0], "name") or "").strip("\u200e ") if bars else title
        elif len(named) > 1:
            outcome["page"] = (f"skipped: {len(named)} apps are named {row['name']} and Settings does not open this one "
                               "by its identifier; set it by hand")
            return outcome
    if title not in titles:
        outcome["page"] = f"skipped: Settings opened `{title or 'nothing'}`, not {row['name']}"
        return outcome

    def label(key: str) -> str:
        return labels.get(key) or CONTROLS[key][0]

    def put(key: str) -> str:
        result = wda.set_toggle(label(key), bool(want[key]), CONTROLS[key][1], dry_run)
        # Not every app has every control: one that never asked for sounds has no Sounds switch.
        outcome[key] = "not offered" if result == "absent" else result
        return outcome[key]

    for key in (k for k in CONTROLS if CONTROLS[k][2] == "app" and k in want):
        put(key)
    wanted = [k for k in CONTROLS if CONTROLS[k][2] == "notifications" and k in want]
    if not wanted:
        return outcome
    rows = _notifications_row(wda, labels.get("notifications_row") or NOTIFICATIONS_ROW)
    if len(rows) != 1:
        outcome["notifications"] = "none: the app has not asked to send notifications yet"
        return outcome
    wda.show(rows[0])
    wda.click(rows[0])
    if not _wait(wda, f"type == 'XCUIElementTypeSwitch' AND label == {wda.quote(label('allow'))}"):
        outcome["notifications"] = "skipped: the Notifications pane did not open"
        return outcome
    master = wda.toggle(label("allow"))
    allowed = wda.is_on(master) if master else None
    if allowed is None:
        outcome["allow"] = "unreadable"
        return outcome
    if want.get("allow") is False:
        put("allow")
        return outcome  # with notifications off, the pane shows nothing else
    if not allowed:
        # Off is a choice somebody made on the device, and the first full run
        # on a phone in use (2026-12-26) would have switched 13 of its first
        # 18 apps back on. So it stays off unless the run was told otherwise.
        if not (turn_on and want.get("allow")):
            outcome["allow"] = "left off"
            return outcome
        if put("allow") != "changed":
            return outcome  # a dry run cannot read the controls that only show once it is on
        time.sleep(1.0)     # the pane grows its other controls
    elif "allow" in want:
        outcome["allow"] = "already"
    rest = [k for k in wanted if k != "allow"]
    for key in rest:
        put(key)
    if rest and all(outcome[k] == "not offered" for k in rest):
        known = [k for k in CONTROLS if CONTROLS[k][2] == "notifications" and k != "allow"]
        if not any(wda.toggle(label(k), CONTROLS[k][1]) for k in known):
            outcome["pane"] = ("skipped: none of the controls this tool knows is on the pane (another language or "
                               "iOS version: name them in settings.automation.labels)")
    return outcome


def _drive(manifest: Manifest, device: Device, ui: Ui, rows: List[Dict[str, Any]], turn_on: bool,
           each, env=None) -> int:
    """Visit each app in Settings and hand its outcome to `each(row, outcome)`.
    Returns how many apps were not visited at all."""
    automation = manifest["settings"].get("automation", {})
    labels = automation.get("labels", {})
    dry_run = device.runner.dry_run
    with Wda(device, ui, automation.get("wda_bundle_id"), env) as wda:
        if not wda.start():
            ui.todo(f"{len(rows)} app(s) need their notification settings set; WebDriverAgent is not available, "
                    "so `ios-setup notifications plan` lists them to set by hand", INSTALL_HINT)
            return len(rows)
        if wda.locked():
            ui.todo("unlock the device and run `ios-setup notifications apply` again")
            return len(rows)
        ui.info(f"{'checking' if dry_run else 'setting'} {len(rows)} app(s); leave the device alone until this ends")
        revivals = 0
        for index, row in enumerate(rows):
            first: Dict[str, str] = {}
            try:
                outcome = apply_app(wda, row, labels, dry_run, turn_on, first)
            except WdaError as exc:
                # One more try on a fresh page: an element can go stale while a
                # page redraws, and WebDriverAgent itself can stop answering.
                if not wda.alive():
                    revivals += 1
                    if revivals > 3 or not wda.revive():
                        each(row, dict(first, page=f"skipped: {exc}"))
                        ui.fail("WebDriverAgent stopped answering; run the same command again to go on from here")
                        return len(rows) - index - 1
                outcome = {}
                try:
                    apply_app(wda, row, labels, dry_run, turn_on, outcome)
                except WdaError as again:
                    outcome["page"] = f"skipped: {again}"
                for key, value in first.items():
                    if value == "changed" and outcome.get(key) in (None, "already"):
                        outcome[key] = "changed"  # the first try made it; the second only found it made
            if str(outcome.get("page", "")).startswith("skipped") and wda.locked():
                # A long run can outlast the device's auto-lock; every page after that would be "nothing".
                ui.fail("the device locked; unlock it and run the same command again to go on from here")
                return len(rows) - index
            each(row, outcome)
    return 0


def _read_done(path: Path) -> Dict[str, Any]:
    try:
        data = read_json(path) if path.is_file() else {}
    except SetupError:
        return {}
    return data if isinstance(data, dict) else {}


def apply_plan(manifest: Manifest, device: Device, ui: Ui, env=None, everything: bool = False,
               only: Optional[List[str]] = None, turn_on: Optional[bool] = None) -> Dict[str, int]:
    policy = manifest["settings"]["notifications"]
    turn_on = bool(policy.get("turn_on")) if turn_on is None else turn_on
    rows = [r for r in plan(manifest, device, env) if r["profile"] != "keep" and r["want"]]
    if only:
        rows = [r for r in rows if r["bundle_id"] in only or r["name"] in only]
    done_path = _state_path(device, "notifications.json", env)
    done = {} if device.ignore_records else _read_done(done_path)
    # Asked before anything is written here (records.proven).
    own = not device.runner.dry_run and records.proven(device, env)

    def settled(row: Dict[str, Any]) -> bool:
        entry = done.get(row["bundle_id"]) or {}
        return entry.get("want") == row["want"] and not (turn_on and entry.get("left_off"))

    if not everything:
        rows = [r for r in rows if not settled(r)]
    counts = {"apps": len(rows), "changed": 0, "already": 0, "left_off": 0, "no_pane": 0, "problems": 0}
    if not rows:
        ui.ok("every app already has its notification profile")
        if own:
            records.stamp(device, ui, env)
        return counts
    dry_run = device.runner.dry_run
    left: Dict[str, List[str]] = {}

    def each(row: Dict[str, Any], outcome: Dict[str, str]) -> None:
        bad = {k: v for k, v in outcome.items() if v in PROBLEMS or v.startswith("skipped")}
        changed = sorted(k for k, v in outcome.items() if v in ("changed", "would"))
        off = outcome.get("allow") == "left off"
        if bad:
            counts["problems"] += 1
            made = f"changed {', '.join(changed)}; " if changed else ""
            ui.warn(f"{row['name']} ({row['profile']}): {made}" + ", ".join(f"{k} {v}" for k, v in sorted(bad.items())))
        elif str(outcome.get("notifications", "")).startswith("none"):
            counts["no_pane"] += 1
        elif off:
            counts["left_off"] += 1
            left.setdefault(row["profile"], []).append(row["name"])
        elif changed:
            counts["changed"] += 1
            (ui.would if dry_run else ui.ok)(f"{row['name']} -> {row['profile']}: " + ", ".join(changed))
        else:
            counts["already"] += 1
        if dry_run:
            return
        # What each control was before this tool first changed it, kept across
        # runs and written even when another control failed: it is the only
        # record that lets `notifications undo` put an app back.
        earlier = done.get(row["bundle_id"]) or {}
        before = dict(earlier.get("before") or {})
        for key in (k for k, v in outcome.items() if v == "changed"):
            before.setdefault(key, not bool(row["want"][key]))
        complete = not bad and "notifications" not in outcome
        if not (complete or before):
            return
        entry: Dict[str, Any] = {"profile": row["profile"], "before": before, "on": time.strftime("%Y-%m-%d")}
        if complete:
            entry["want"] = row["want"]  # an app with a problem is visited again by the next run
        if off:
            entry["left_off"] = True
        done[row["bundle_id"]] = entry
        write_json(done_path, done)

    unvisited = _drive(manifest, device, ui, rows, turn_on, each, env)  # `each` counts too, so not `+=` on one line
    counts["problems"] += unvisited
    if own:
        records.stamp(device, ui, env)
    if counts["no_pane"] and not dry_run:
        ui.todo(f"{counts['no_pane']} app(s) have not asked to notify yet: open them, then run "
                "`ios-setup notifications apply`",
                "open the apps that have not asked to notify yet, then run `ios-setup notifications apply`")
    ui.info(f"{counts['changed']} {'would change' if dry_run else 'changed'}, {counts['already']} already right, "
            f"{counts['left_off']} off on the device and left off, "
            f"{counts['no_pane']} have not asked to notify yet (run again after first use), {counts['problems']} need a look")
    for profile in sorted(left):
        names = left[profile]
        if profile == policy.get("default") and len(names) > 8:
            ui.info(f"left off, {profile}: {len(names)} app(s)")
        else:
            ui.info(f"left off, {profile}: " + ", ".join(names))
    if left:
        ui.info("an app whose notifications are off stays off; "
                "`ios-setup notifications apply --turn-on --app NAME` switches one on and gives it its profile")
    return counts


def undo(manifest: Manifest, device: Device, ui: Ui, env=None, only: Optional[List[str]] = None) -> Dict[str, int]:
    """Put back what `apply` changed, from the record it kept per control."""
    done_path = _state_path(device, "notifications.json", env)
    done = {} if device.ignore_records else _read_done(done_path)
    apps = device.apps()
    rows = []
    for bundle, entry in done.items():
        before = (entry or {}).get("before") or {}
        if not before or bundle not in apps:
            continue
        name = _app_name(apps[bundle], bundle)
        if only and bundle not in only and name not in only:
            continue
        rows.append({"bundle_id": bundle, "name": name, "titles": _app_titles(apps[bundle], bundle),
                     "profile": "as it was", "want": dict(before)})
    rows.sort(key=lambda r: r["name"].lower())
    counts = {"apps": len(rows), "changed": 0, "already": 0, "problems": 0}
    if not rows:
        ui.ok("nothing to put back: no change made by this tool is on record")
        return counts
    dry_run = device.runner.dry_run

    def each(row: Dict[str, Any], outcome: Dict[str, str]) -> None:
        bad = {k: v for k, v in outcome.items()
               if v in PROBLEMS or v == "left off" or v.startswith("skipped") or v.startswith("none")}
        changed = sorted(k for k, v in outcome.items() if v in ("changed", "would"))
        if bad:
            counts["problems"] += 1
            ui.warn(f"{row['name']}: " + ", ".join(f"{k} {v}" for k, v in sorted(bad.items())))
            return
        if changed:
            counts["changed"] += 1
            (ui.would if dry_run else ui.ok)(f"{row['name']}: put back {', '.join(changed)}")
        else:
            counts["already"] += 1
        if not dry_run:
            done.pop(row["bundle_id"], None)
            write_json(done_path, done)

    unvisited = _drive(manifest, device, ui, rows, True, each, env)
    counts["problems"] += unvisited
    ui.info(f"{counts['changed']} {'would be put back' if dry_run else 'put back'}, "
            f"{counts['already']} already as they were, {counts['problems']} need a look")
    return counts


def run(manifest: Manifest, device: Device, ui: Ui, env=None) -> Dict[str, Any]:
    """The settings stage of a full run."""
    report: Dict[str, Any] = {}
    facts = probes(device)
    for key, good, bad in (
            ("backup_encrypted", "computer backups are encrypted", "computer backups are not encrypted"),
            ("storage_headroom", "at least a tenth of the storage is free", "less than a tenth of the storage is free")):
        if facts[key] is True:
            ui.ok(good)
        elif facts[key] is False:
            ui.warn(bad)
    at = facts["computer_backup_at"]
    when = time.strftime("%Y-%m-%d", time.localtime(at)) if at is not None else "never"
    if facts["backed_up"]:
        ways = ["iCloud Backup is on"] if facts["icloud_backup"] else []
        ways += [f"last computer backup {when}"] if at is not None else []
        ui.ok("backed up: " + "; ".join(ways))
    elif facts["backed_up"] is False:
        ui.warn(f"no backup of the last {BACKUP_FRESH_DAYS} days: iCloud Backup is off, last computer backup: {when}. "
                "Run `ios-setup backup`, or turn on iCloud Backup in Settings > [your name] > iCloud > iCloud Backup")
    if manifest["settings"]["notifications"].get("enabled") and device.runner.dry_run:
        rows = [r for r in plan(manifest, device, env) if r["profile"] != "keep" and r["want"]]
        ui.would(f"bring {len(rows)} app(s) to their notification profile "
                 "(`ios-setup --dry-run notifications apply` reads each one on the device)")
    elif manifest["settings"]["notifications"].get("enabled"):
        report["notifications"] = apply_plan(manifest, device, ui, env)
    else:
        ui.info("per-app notification settings are off (settings.notifications.enabled)")
    left = pending(manifest, device, env)
    report["checklist_pending"] = len(left)
    if left:
        ui.todo(f"{len(left)} setting(s) are yours to make; `ios-setup checklist --walk` goes through them")
    return report
