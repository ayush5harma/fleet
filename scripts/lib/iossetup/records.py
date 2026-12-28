"""The per-device records, and whether they still describe the device.

This Mac remembers, per UDID, which apps got their notification profile and
what they were before, and which checklist items are answered. An erase keeps
the UDID, so nothing in the name says those records are about a phone that no
longer exists. No value the device reports is documented to change at an erase
(looked 2026-12-29), so the tool leaves a mark of its own: an empty file in the
device's media folder, which an erase destroys with the rest of the data. The
mark has not yet been written or read on a real device.

Records that are not used are renamed, never deleted.
"""
from __future__ import annotations

import os
import shutil
import tempfile
import time
import uuid
from pathlib import Path
from typing import Dict, List, Optional

from .device import Device
from .manifest import Manifest
from .util import SetupError, Ui, read_json, state_dir
from .wda import DEFAULT_RUNNER

RECORDS = ("notifications.json", "checklist.json", "appstore-proven")
MARK_PREFIX = "ios-setup-mark-"


Env = Optional[Dict[str, str]]


def _folder(device: Device, env: Env = None) -> Path:
    return state_dir(env) / device.udid


def _token(device: Device, env: Env = None) -> str:
    path = _folder(device, env) / "mark"
    return path.read_text().strip() if path.is_file() else ""


def _marked(device: Device, token: str) -> Optional[bool]:
    """Whether the device holds the mark; None when its files could not be listed."""
    result = device.pmd3("afc", "ls", "/", timeout=60)
    # A listing starts with the folder itself, so silence is a failed read.
    if not result.ok or not result.out.strip():
        return None
    names = {line.strip().rstrip("/").rsplit("/", 1)[-1] for line in result.out.splitlines()}
    return MARK_PREFIX + token in names


def stamp(device: Device, env: Env = None) -> None:
    """Mark the device as the one the records are about. The Mac keeps the
    token only once the device lists the file."""
    folder = _folder(device, env)
    if device.runner.dry_run or not any((folder / name).is_file() for name in RECORDS):
        return
    token = _token(device, env) or uuid.uuid4().hex[:16]
    if _marked(device, token) is not False:
        return
    private = Path(tempfile.mkdtemp(prefix="ios-setup-mark."))
    try:
        (private / "mark").touch()
        device.pmd3_act("mark the device as the one these records are about",
                        "afc", "push", str(private / "mark"), MARK_PREFIX + token, timeout=60)
    finally:
        shutil.rmtree(private, ignore_errors=True)
    if _marked(device, token):
        (folder / "mark").write_text(token + "\n")


def _contradiction(manifest: Manifest, device: Device, env: Env = None) -> str:
    """What the device shows that the notification records say cannot be."""
    path = _folder(device, env) / "notifications.json"
    try:
        recorded = read_json(path) if path.is_file() else {}
    except SetupError:
        return ""
    if not isinstance(recorded, dict) or not recorded:
        return ""
    apps = device.apps()
    gone = [bundle for bundle in recorded if bundle not in apps]
    if len(gone) * 2 > len(recorded):
        return f"{len(gone)} of the {len(recorded)} apps they name are not on the device"
    runner = manifest["settings"].get("automation", {}).get("wda_bundle_id") or DEFAULT_RUNNER
    given = (env if env is not None else os.environ).get("IOS_SETUP_WDA_URL")
    if not given and runner not in apps:
        return "WebDriverAgent, which made them, is not on the device"
    return ""


def check(manifest: Manifest, device: Device, ui: Ui, env: Env = None, fresh: bool = False) -> None:
    """Before anything reads them: keep the records that are about the device
    as it is, set the others aside, and say which happened."""
    folder = _folder(device, env)
    have: List[Path] = [folder / name for name in RECORDS if (folder / name).is_file()]
    if not have:
        if fresh:
            ui.info("--fresh: there are no records of earlier runs on this device to set aside")
        return
    written = time.strftime("%Y-%m-%d", time.localtime(max(p.stat().st_mtime for p in have)))
    token = _token(device, env)
    marked = _marked(device, token) if token and not fresh else None
    if fresh:
        why = "--fresh was given"
    elif marked is False:
        why = "the device no longer carries the mark of the run that made them (erased or restored since)"
    elif marked:
        why = ""
    else:
        why = _contradiction(manifest, device, env)
    if not why:
        proof = ("the device carries their mark" if marked
                 else "nothing on the device contradicts them; after an erase, run `ios-setup --fresh`")
        ui.info(f"using the records of earlier runs (last written {written}): {proof}")
        return
    stale = f"not using the records of earlier runs (last written {written}): {why}"
    if device.runner.dry_run:
        device.ignore_records = True
        ui.warn(stale + "; a real run would set them aside")
        return
    suffix = time.strftime(".before-%Y%m%d-%H%M%S")
    for path in have:
        path.rename(path.with_name(path.name + suffix))
    (folder / "mark").unlink(missing_ok=True)
    ui.warn(f"{stale}. They are kept in {folder} with the ending {suffix}")
