"""The Home Screen layout: capture it as a readable file, write it back safely.

What the device hands over (`getIconState`, format 2) is a list: the Dock,
then one list per page. Apps in the App Library, the Today View, Lock Screen
widgets, gaps and hidden pages are not in it.

Writing is where phones get hurt, so it follows a fixed procedure, each rule
of which somebody measured on a real device (docs/ios-setup.md has the
sources, read 2026-12-25):

  * never send the list back. A list write, even of an UNCHANGED layout, moved
    33 App Library apps onto one phone's Home Screen. Send the dictionary
    {buttonBar, iconLists, ignored}, where `ignored` names every installed app
    that is to stay off the pages;
  * a widget is only ever MOVED: one that is not on the device already cannot
    be created by a write (nobody has shown it working), so it is reported
    for the person to add. `layout_options.create_widgets` sends such a
    widget anyway, as an experiment whose result the read-back reports;
  * a widget on the device that the file does not name is kept, on a page of
    its own at the end: a write that omits a widget deletes it, and its
    configuration cannot be rebuilt;
  * the layout as it was is saved first, and `ios-setup layout restore` puts
    it back through the same builder.
"""
from __future__ import annotations

import copy
import json
import time
from pathlib import Path
from typing import Any, Dict, List, Optional, Tuple

from .device import Device
from .util import SetupError, Ui, read_json, state_dir, write_json

FORMAT = "ios-setup-layout"
# Keys that differ between two reads of the same layout, or between two
# devices: never compared, never sent.
VOLATILE = ("iconModDate", "bundleVersion")
MAX_PAGES = 15  # a write past this is dropped (measured by others on iOS 27.2)
DOCK_MAX = {"iphone": 4}


# ── Reading: device form -> file form ───────────────────────────────────────
def _widget_ref(raw: Dict[str, Any]) -> Dict[str, str]:
    return {"app": raw.get("containerBundleIdentifier", ""), "extension": raw.get("bundleIdentifier", ""),
            "kind": raw.get("widgetIdentifier", "")}


def item_kind(raw: Any) -> str:
    if isinstance(raw, str):
        return "app"
    if not isinstance(raw, dict):
        return "other"
    if raw.get("listType") == "folder" or (raw.get("iconLists") and "elementType" not in raw
                                           and raw.get("iconType") != "custom"):
        return "folder"
    if raw.get("iconType") == "custom" and isinstance(raw.get("elements"), list):
        return "stack"
    if raw.get("iconType") == "custom" or raw.get("elementType") == "widget":
        return "widget"
    if raw.get("bundleIdentifier") and "webClipURL" not in raw:
        return "app"
    return "other"


def to_file_item(raw: Any) -> Any:
    kind = item_kind(raw)
    if kind == "app":
        return raw if isinstance(raw, str) else raw["bundleIdentifier"]
    if kind == "folder":
        name = raw.get("displayName")
        item: Dict[str, Any] = {"folder": name,
                                "pages": [[to_file_item(i) for i in page] for page in raw.get("iconLists", [])]}
        if not name and raw.get("defaultDisplayName"):
            item["default_name"] = raw["defaultDisplayName"]
        return item
    if kind == "widget":
        ref = _widget_ref(raw)
        ref["size"] = raw.get("gridSize", "")
        return {"widget": ref}
    if kind == "stack":
        return {"stack": {"size": raw.get("gridSize", ""),
                          "widgets": [_widget_ref(e) for e in raw.get("elements", [])]}}
    return {"other": {k: v for k, v in raw.items() if k not in VOLATILE}}


def to_file(state: List[Any], device: Optional[Device] = None) -> Dict[str, Any]:
    layout: Dict[str, Any] = {"format": FORMAT, "version": 1}
    if device is not None:
        layout["device"] = {"class": device.klass, "product_type": device.product_type, "os": device.os_version}
    layout["dock"] = [to_file_item(i) for i in state[0]]
    layout["pages"] = [[to_file_item(i) for i in page] for page in state[1:]]
    return layout


def signature(item: Any) -> str:
    """One file-form item as a comparable string."""
    return json.dumps(item, sort_keys=True, ensure_ascii=False)


def load_file(path: Path) -> Dict[str, Any]:
    data = read_json(path)
    if not isinstance(data, dict) or data.get("format") != FORMAT:
        raise SetupError(f"{path} is not a layout file (it has no `\"format\": \"{FORMAT}\"`)")
    if data.get("version") != 1:
        raise SetupError(f"{path}: layout version {data.get('version')} is not supported")
    if not isinstance(data.get("dock"), list) or not isinstance(data.get("pages"), list):
        raise SetupError(f"{path}: a layout needs a `dock` list and a `pages` list")
    return data


def bundle_ids(items: List[Any]) -> List[str]:
    """Every app bundle id placed in file-form items, folders included."""
    found: List[str] = []
    for item in items:
        if isinstance(item, str):
            found.append(item)
        elif isinstance(item, dict) and "folder" in item:
            for page in item.get("pages", []):
                found.extend(bundle_ids(page))
    return found


# ── Writing: file form -> the dictionary a device accepts ───────────────────
class Plan:
    """What a write would do, worked out before anything is sent."""

    def __init__(self):
        self.payload: Dict[str, Any] = {}
        self.target: Dict[str, Any] = {}        # file form of what the payload asks for
        self.skipped_apps: List[str] = []       # named in the file, not installed
        self.missing_widgets: List[str] = []    # named in the file, not on the device
        self.kept_widgets: List[str] = []       # on the device, not in the file: kept
        self.problems: List[str] = []           # reasons the write is refused
        self.unchanged = False


def _describe_widget(item: Dict[str, Any]) -> str:
    if "widget" in item:
        w = item["widget"]
        return f"{w.get('kind') or 'widget'} ({w.get('app')}, {w.get('size')})"
    s = item.get("stack", {})
    names = ", ".join(w.get("kind", "") for w in s.get("widgets", []))
    return f"stack of {len(s.get('widgets', []))} ({names}; {s.get('size')})"


def _clean(raw: Any) -> Any:
    if isinstance(raw, dict):
        return {k: _clean(v) for k, v in raw.items() if k not in VOLATILE}
    if isinstance(raw, list):
        return [_clean(v) for v in raw]
    return raw


def _raw_custom(raw: Dict[str, Any]) -> Dict[str, Any]:
    """A widget or stack as it is sent: the dictionary as read, with the one
    addition that keeps a single widget's own configuration across the write
    (its element id sent back as `uniqueIdentifier`; never on a stack)."""
    out = _clean(copy.deepcopy(raw))
    if "uniqueIdentifier" not in out and out.get("userSelectedElementIdentifier") and "elements" not in out:
        out["uniqueIdentifier"] = out["userSelectedElementIdentifier"]
    return out


def build_plan(layout: Dict[str, Any], state: List[Any], installed: Dict[str, Dict[str, Any]],
               device_class: str, create_widgets: bool = False) -> Plan:
    plan = Plan()
    placeable = {b for b, a in installed.items() if a.get("ApplicationType") in ("User", "System")}

    # What is on the device now, to reuse: widgets and stacks by what they
    # are, folders by name, anything else by its own description.
    pool: Dict[str, List[Dict[str, Any]]] = {}
    folders: Dict[str, Dict[str, Any]] = {}
    for item in (i for page in state for i in page):
        kind = item_kind(item)
        if kind in ("widget", "stack", "other"):
            pool.setdefault(signature(to_file_item(item)), []).append(item)
        elif kind == "folder":
            key = item.get("displayName") or item.get("defaultDisplayName") or ""
            folders.setdefault(key, item)

    placed: List[str] = []

    def app(bundle: str) -> Optional[Dict[str, Any]]:
        if bundle in placed:
            plan.problems.append(f"{bundle} is placed more than once in the layout file")
            return None
        if bundle not in placeable:
            plan.skipped_apps.append(bundle)
            return None
        placed.append(bundle)
        return {"bundleIdentifier": bundle, "displayIdentifier": bundle}

    def convert(item: Any) -> Tuple[Optional[Any], Optional[Any]]:
        """(what to send, its file form), or (None, None) when it is left out."""
        if isinstance(item, str):
            raw = app(item)
            return (raw, item) if raw else (None, None)
        if not isinstance(item, dict):
            plan.problems.append(f"the layout file has an item that is neither text nor an object: {item!r}")
            return None, None
        if "folder" in item:
            pages_raw, pages_file = [], []
            for page in item.get("pages", []):
                converted = [convert(i) for i in page]
                kept = [(r, f) for r, f in converted if r is not None]
                if kept:
                    pages_raw.append([r for r, _ in kept])
                    pages_file.append([f for _, f in kept])
            if not pages_raw:
                return None, None  # every app in it is missing: no empty folder
            name = item.get("folder")
            existing = folders.get(name or item.get("default_name") or "")
            # `listType: folder` is the spelling that survives; a folder sent
            # with `iconType: folder` disappears without an error.
            raw: Dict[str, Any] = _clean({k: v for k, v in (existing or {}).items() if k != "iconLists"})
            raw["listType"] = "folder"
            if raw.get("iconType") == "folder":
                del raw["iconType"]  # carried over from the read, it would drop the folder
            if name:
                raw["displayName"] = name
            elif item.get("default_name"):
                raw.setdefault("defaultDisplayName", item["default_name"])
            raw["iconLists"] = pages_raw
            out = {"folder": name, "pages": pages_file}
            if not name and item.get("default_name"):
                out["default_name"] = item["default_name"]
            return raw, out
        if "widget" in item or "stack" in item or "other" in item:
            have = pool.get(signature(item)) or []
            if have:
                return _raw_custom(have.pop(0)), item
            if "other" in item:
                return None, None
            if create_widgets and "widget" in item:
                w = item["widget"]
                return ({"elementType": "widget", "iconType": "custom", "gridSize": w.get("size"),
                         "bundleIdentifier": w.get("extension"), "containerBundleIdentifier": w.get("app"),
                         "widgetIdentifier": w.get("kind")}, item)
            plan.missing_widgets.append(_describe_widget(item))
            return None, None
        plan.problems.append(f"the layout file has an item of no known kind: {sorted(item)}")
        return None, None

    def convert_list(items: List[Any]) -> Tuple[List[Any], List[Any]]:
        pairs = [convert(i) for i in items]
        kept = [(r, f) for r, f in pairs if r is not None]
        return [r for r, _ in kept], [f for _, f in kept]

    dock_raw, dock_file = convert_list(layout.get("dock", []))
    pages_raw, pages_file = [], []
    for page in layout.get("pages", []):
        raw, filed = convert_list(page)
        if raw:
            pages_raw.append(raw)
            pages_file.append(filed)

    leftover = [i for items in pool.values() for i in items if item_kind(i) in ("widget", "stack")]
    if leftover:
        pages_raw.append([_raw_custom(i) for i in leftover])
        pages_file.append([to_file_item(i) for i in leftover])
        plan.kept_widgets = [_describe_widget(to_file_item(i)) for i in leftover]

    limit = DOCK_MAX.get(device_class)
    if limit is not None and len(dock_raw) > limit:
        plan.problems.append(f"the Dock holds {limit} items on this device; the layout file puts {len(dock_raw)} there")
    if len(pages_raw) > MAX_PAGES:
        plan.problems.append(f"{len(pages_raw)} pages; iOS keeps {MAX_PAGES} and drops the rest of a write")

    # Everything installed that is not placed stays in the App Library. This
    # list is what stops a write from spilling the library onto the pages, so
    # it is computed from the device's own app list, last, and in full.
    ignored = sorted(placeable - set(placed))
    # A web clip that is not placed comes back by itself unless it is named
    # here too.
    for item in (i for items in pool.values() for i in items if item_kind(i) == "other"):
        ident = item.get("displayIdentifier")
        if ident:
            ignored.append(ident)
    overlap = set(ignored) & set(placed)
    if overlap:
        plan.problems.append("internal error: placed and ignored overlap: " + ", ".join(sorted(overlap)))

    plan.payload = {"buttonBar": dock_raw, "iconLists": pages_raw, "ignored": ignored}
    plan.target = {"dock": dock_file, "pages": pages_file}
    current = to_file(state)
    plan.unchanged = (current["dock"] == dock_file and current["pages"] == pages_file)
    return plan


def differences(want: Dict[str, Any], have: Dict[str, Any]) -> List[str]:
    """Where the device's layout differs from what was asked, in words."""
    out: List[str] = []
    if want["dock"] != have["dock"]:
        out.append("the Dock differs")
    if len(want["pages"]) != len(have["pages"]):
        out.append(f"{len(have['pages'])} pages on the device, {len(want['pages'])} asked for")
    for index, (a, b) in enumerate(zip(want["pages"], have["pages"]), start=1):
        if a != b:
            missing = [x for x in map(signature, a) if x not in set(map(signature, b))]
            out.append(f"page {index} differs" + (f" ({len(missing)} item(s) not where asked)" if missing else " (order)"))
    return out


def snapshot(device: Device, state: List[Any], env=None) -> Path:
    path = state_dir(env) / device.udid / "layout-snapshots" / (time.strftime("%Y%m%d-%H%M%S") + ".json")
    layout = to_file(state, device)
    layout["raw"] = state
    write_json(path, layout)
    return path


def send(device: Device, payload: Dict[str, Any]) -> Dict[str, Any]:
    python = device.tools.pmd3_python()
    if not python:
        raise SetupError("cannot find the Python that pymobiledevice3 runs in, which the layout write needs; "
                         "set IOS_SETUP_PMD3_PYTHON to it")
    helper = str(Path(__file__).with_name("pmd3_helper.py"))
    request = json.dumps({"udid": device.udid, "payload": payload, "wait": 5})
    result = device.runner.read([python, helper, "set-icon-state"], input=request, timeout=60)
    try:
        answer = json.loads(result.out.strip().splitlines()[-1])
    except (ValueError, IndexError):
        raise SetupError(f"the layout write did not run: {result.tail() or 'no output'}")
    if not answer.get("ok"):
        raise SetupError(f"the layout write failed: {answer.get('error', 'unknown error')}")
    return answer


def apply(device: Device, layout: Dict[str, Any], ui: Ui, create_widgets: bool = False,
          assume_yes: bool = False, env=None, settle: float = 3.0, reads: int = 6) -> bool:
    """Write `layout` to the device. True when the device ends up as asked."""
    state = device.icon_state()
    plan = build_plan(layout, state, device.apps(), device.klass, create_widgets)
    for bundle in plan.skipped_apps:
        ui.info(f"not installed, left out of the layout: {bundle}")
    for widget in plan.missing_widgets:
        ui.todo(f"add this widget by hand, a write cannot create one: {widget}",
                "add the widgets named under Home Screen, then run `ios-setup --only layout`")
    for widget in plan.kept_widgets:
        ui.info(f"on the device but not in the layout file, kept on a last page: {widget}")
    if plan.problems:
        for problem in plan.problems:
            ui.fail(problem)
        return False
    if plan.unchanged:
        ui.ok("the Home Screen already matches the layout file")
        return True
    placed = len(bundle_ids(plan.target["dock"])) + sum(len(bundle_ids(p)) for p in plan.target["pages"])
    summary = (f"write the Home Screen: {len(plan.target['dock'])} in the Dock, "
               f"{len(plan.target['pages'])} page(s), {placed} app(s) placed, "
               f"{len(plan.payload['ignored'])} left in the App Library")
    if device.runner.dry_run:
        ui.would(summary)
        return True
    ui.info("gaps between icons and hidden pages do not survive a layout write")
    if not assume_yes and not ui.ask(summary[0].upper() + summary[1:] + "?", default=False):
        ui.todo("Home Screen layout not written (not confirmed); run `ios-setup layout apply` when ready")
        return False
    saved = snapshot(device, state, env)
    ui.info(f"the layout as it was is saved at {saved}")
    if device.icon_state() != state:
        ui.fail("the Home Screen changed while the write was being prepared; nothing was sent, run it again")
        return False
    answer = send(device, plan.payload)
    ui.info(f"sent (device answered: {answer.get('answered')})")
    remaining: List[str] = []
    for _ in range(reads):
        time.sleep(settle)
        remaining = differences(plan.target, to_file(device.icon_state()))
        if not remaining:
            ui.ok("the Home Screen matches the layout file")
            return True
    for line in remaining:
        ui.warn(f"after the write: {line}")
    ui.todo(f"to put the previous layout back: ios-setup layout restore '{saved}'", "")
    return False


def capture(device: Device, path: Path, ui: Ui) -> Dict[str, Any]:
    layout = to_file(device.icon_state(), device)
    apps = bundle_ids(layout["dock"]) + sum((bundle_ids(p) for p in layout["pages"]), [])
    widgets = sum(1 for page in layout["pages"] for i in page if isinstance(i, dict) and ("widget" in i or "stack" in i))
    if device.runner.dry_run:
        ui.would(f"save the Home Screen layout to {path}")
    else:
        write_json(path, layout)
        ui.ok(f"Home Screen layout saved to {path}")
    ui.info(f"{len(layout['dock'])} in the Dock, {len(layout['pages'])} page(s), {len(apps)} app(s) on them, "
            f"{widgets} widget(s) or stack(s)")
    ui.info("not captured, because the device does not hand them over: the Today View, Lock Screen widgets, "
            "gaps, and apps that live only in the App Library")
    return layout
