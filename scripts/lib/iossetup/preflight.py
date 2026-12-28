"""What a full run can see is missing before it changes anything."""
from __future__ import annotations

import os
from typing import Dict, List, Optional

from . import apps as apps_mod
from .device import Device
from .manifest import Manifest
from .util import Ui, version_key
from .wda import DEFAULT_RUNNER, INSTALL_HINT

# The newest Eider release without the setup-file import, which was merged the
# same day, later (ayush5harma/eider#82, 2026-12-28). A build of Eider's main
# branch carried the same number and does import, so this is said, not enforced.
# 0.2.3 reads the file (run against an iPad, 2026-12-29).
EIDER_LAST_WITHOUT_IMPORT = "0.2.2"


def shortlist(names: List[str], most: int = 6) -> str:
    shown = ", ".join(names[:most])
    return shown + (f" and {len(names) - most} more" if len(names) > most else "")


def report(manifest: Manifest, device: Device, ui: Ui, chosen: List[str], plan: Optional[apps_mod.AppPlan],
           unread: bool, env: Optional[Dict[str, str]] = None) -> None:
    found = len(ui.todos)
    items = plan.items if plan else []
    coming = {i.bundle_id: i for i in items if i.action in ("install", "update")}

    if device.developer_mode() is False:
        ui.todo("Developer Mode is off: apps signed for development, yours and WebDriverAgent, will not open. "
                "Turn it on in Settings > Privacy & Security > Developer Mode and restart",
                "turn on Developer Mode (Settings > Privacy & Security), then restart")

    wants = [what for stage, key, what in (("settings", manifest["settings"]["notifications"], "notification settings"),
                                           ("mail", manifest.get("mail", {}), "Mail options"))
             if stage in chosen and key.get("enabled")]
    runner = manifest["settings"].get("automation", {}).get("wda_bundle_id") or DEFAULT_RUNNER
    given = (env if env is not None else os.environ).get("IOS_SETUP_WDA_URL")
    if wants and not given and runner not in coming and device.installed_version(runner) is None:
        ui.todo(f"WebDriverAgent is not on the device: no {' and no '.join(wants)} will be set",
                INSTALL_HINT)

    if "eider" in chosen and manifest["eider"].get("handover"):
        bundle = manifest["eider"].get("bundle_id")
        have = device.installed_version(bundle)
        item = coming.get(bundle)
        version, seen = (item.available, "offered") if item else (have, "installed")
        if have is None and not item:
            ui.todo("Eider is not on the device and this run will not install it: nothing is handed to it",
                    "install Eider, then run `ios-setup --only eider`")
        elif not version:
            ui.info("Eider's version could not be read, so whether it reads the hand-over file is not known")
        elif version_key(version) <= version_key(EIDER_LAST_WITHOUT_IMPORT):
            ui.todo(f"Eider {version} ({seen}): releases up to {EIDER_LAST_WITHOUT_IMPORT} do not read the hand-over "
                    "file, so expect no answer (a build of Eider's main branch has the same number and does)",
                    "give Eider its sources and certificate by hand, unless it answers this run")

    missing = [i.name for i in apps_mod.unfound(plan)] if plan else []
    if missing:
        note = " (a source was not read, see above)" if unread or apps_mod.offline(env) else ""
        ui.todo(f"no install file in any source or ipa_dirs for {len(missing)} of your apps{note}: {shortlist(missing)}",
                f"find an install file for: {shortlist(missing)}")

    if len(ui.todos) == found:
        ui.ok("nothing is missing that can be seen from here")
