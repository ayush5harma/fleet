"""The per-device records, and whether they still describe the device.

This Mac remembers, per UDID, which apps got their notification profile and
what they were before, and which checklist items are answered. An erase keeps
the UDID, so nothing in the name says those records are about a phone that no
longer exists. No value the device reports is documented to change at an erase
(looked 2026-12-29), so the tool leaves a mark of its own: an empty file in the
device's media folder, which an erase destroys with the rest of the data. The
mark has not yet been written or read on a real device.

The device is taken to be the one in daily use unless something says
otherwise: records are set aside only on a mark that is gone, on most of
several recorded apps being gone, or on --fresh. A mark is left only when
every answer on record was written by a run that could mark it, so records
merely not contradicted never come to count as proven. Records that are not
used are renamed, never deleted.
"""
from __future__ import annotations

import shutil
import tempfile
import time
import uuid
from pathlib import Path
from typing import Dict, List, Optional

from .device import Device
from .util import SetupError, Ui, read_json, state_dir

ANSWERS = ("notifications.json", "checklist.json")   # what the person would miss
RECORDS = ANSWERS + ("appstore-proven",)
MARK_PREFIX = "ios-setup-mark-"
# Fewer recorded apps than this and "most of them are gone" is somebody
# tidying an everyday phone, not an erase.
MIN_RECORDED = 5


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


def proven(device: Device, env: Env = None) -> bool:
    """Whether every answer on record is about the device as it is: there is
    none yet, or the device carries their mark. A run asks before it writes,
    and marks the device afterwards only if so."""
    if not any((_folder(device, env) / name).is_file() for name in ANSWERS):
        return True
    token = _token(device, env)
    return bool(token) and _marked(device, token) is True


def stamp(device: Device, ui: Ui, env: Env = None) -> None:
    """Mark the device as the one the records are about. Only for records that
    were `proven` before this run wrote to them. The Mac keeps the token only
    once the device lists the file."""
    folder = _folder(device, env)
    if device.runner.dry_run or not any((folder / name).is_file() for name in ANSWERS):
        return
    token = _token(device, env) or uuid.uuid4().hex[:16]
    marked = _marked(device, token)
    if marked is False:
        private = Path(tempfile.mkdtemp(prefix="ios-setup-mark."))
        try:
            (private / "mark").touch()
            device.pmd3_act("mark the device as the one these records are about",
                            "afc", "push", str(private / "mark"), MARK_PREFIX + token, timeout=60)
        finally:
            shutil.rmtree(private, ignore_errors=True)
        marked = _marked(device, token)
    if marked:
        (folder / "mark").write_text(token + "\n")
    else:
        ui.warn("could not leave the mark on the device that tells an erase by; after an erase, "
                "run `ios-setup --fresh`")


def _contradiction(device: Device, env: Env = None) -> str:
    """What the device shows that the notification records say cannot be."""
    path = _folder(device, env) / "notifications.json"
    try:
        recorded = read_json(path) if path.is_file() else {}
    except SetupError:
        return ""
    if not isinstance(recorded, dict) or len(recorded) < MIN_RECORDED:
        return ""
    apps = device.apps()
    gone = [bundle for bundle in recorded if bundle not in apps]
    if len(gone) * 2 > len(recorded):
        return f"{len(gone)} of the {len(recorded)} apps they name are not on the device"
    return ""


def check(device: Device, ui: Ui, env: Env = None, fresh: bool = False, look_only: bool = False) -> None:
    """Before anything reads them: keep the records that are about the device
    as it is, set the others aside, and say which happened. `look_only`, like a
    dry run, renames nothing and only leaves the stale ones uncounted."""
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
        why = _contradiction(device, env)
    if not why:
        proof = ("the device carries their mark" if marked else
                 "no mark proves they are about it as it is now; if it was erased, run `ios-setup --fresh`")
        ui.info(f"using the records of earlier runs (last written {written}): {proof}")
        return
    stale = f"not using the records of earlier runs (last written {written}): {why}"
    if device.runner.dry_run or look_only:
        device.ignore_records = True
        ui.warn(stale + "; a real run would set them aside")
        return
    suffix = time.strftime(".before-%Y%m%d-%H%M%S")
    for path in have:
        path.rename(path.with_name(path.name + suffix))
    (folder / "mark").unlink(missing_ok=True)
    ui.warn(f"{stale}. They are kept in {folder} with the ending {suffix}")
