"""Configuration profiles (.mobileconfig): Wi-Fi, VPN, mail accounts, fonts,
certificates, DNS. The declarative part of Settings that Apple supports on a
device nobody supervises.

A profile already on the device, by its PayloadIdentifier, is left alone. A
missing one is sent, and then the person approves it on the device: iOS gives
no way around that without supervision, it holds one pending profile at a
time, and it forgets one that is not approved within eight minutes (Apple's
"Install a configuration profile" support page, read 2026-12-25). So profiles
go one by one, each waited for.
"""
from __future__ import annotations

import plistlib
import time
from pathlib import Path
from typing import Any, Dict, List, Optional

from .device import Device
from .manifest import Manifest
from .util import SetupError, Ui, ensure_local, expand, variables

APPROVE = "Settings > General > VPN & Device Management > Downloaded Profile > Install"


def read_profile(path: Path, device: Device) -> Dict[str, str]:
    ensure_local(path)
    try:
        raw = path.read_bytes()
    except OSError as exc:
        raise SetupError(f"cannot read the profile {path}: {exc.strerror or exc}") from exc
    try:
        data = plistlib.loads(raw)
    except Exception:
        # A signed profile is a CMS envelope around the same plist.
        security = device.tools.need("security", "it opens a signed profile")
        result = device.runner.read([security, "cms", "-D", "-i", str(path)], timeout=30)
        start = result.out.find("<?xml")
        if not result.ok or start < 0:
            raise SetupError(f"{path.name} is not a configuration profile")
        data = plistlib.loads(result.out[start:].encode("utf-8"))
    identifier = data.get("PayloadIdentifier")
    if not identifier:
        raise SetupError(f"{path.name} has no PayloadIdentifier")
    return {"identifier": str(identifier), "name": str(data.get("PayloadDisplayName") or path.stem)}


def wanted(manifest: Manifest, device: Device, env=None) -> List[Dict[str, Any]]:
    values = variables(manifest.folder, env)
    found = []
    for entry in manifest.get("profiles", []):
        item = {"path": entry} if isinstance(entry, str) else dict(entry)
        if not item.get("path"):
            raise SetupError("profiles: each entry is a path, or an object with `path`")
        devices = item.get("devices")
        if devices and device.klass not in devices and manifest.label not in devices:
            continue
        item["path"] = expand(item["path"], values, manifest.folder)
        found.append(item)
    return found


def run(manifest: Manifest, device: Device, ui: Ui, wait: Optional[float] = None, env=None) -> Dict[str, List[str]]:
    report: Dict[str, List[str]] = {"present": [], "installed": [], "pending": [], "failed": []}
    items = wanted(manifest, device, env)
    if not items:
        ui.info("no profiles declared")
        return report
    have = {p["identifier"] for p in device.profiles()}
    if wait is None:
        wait = 480.0 if ui.interactive else 0.0
    for item in items:
        try:
            info = read_profile(item["path"], device)
        except SetupError as exc:
            ui.fail(str(exc))
            report["failed"].append(str(item["path"]))
            continue
        if info["identifier"] in have:
            ui.ok(f"profile present: {info['name']}")
            report["present"].append(info["name"])
            continue
        result = device.pmd3_act(f"send the profile {info['name']} to the device", "profile", "install", str(item["path"]))
        if result is None:
            report["installed"].append(info["name"])
            continue
        if not result.ok:
            ui.fail(f"could not send the profile {info['name']}: {result.tail(2)}")
            report["failed"].append(info["name"])
            continue
        ui.todo(f"approve {info['name']} on the device: {APPROVE}")
        deadline = time.monotonic() + wait
        approved = False
        while time.monotonic() < deadline:
            time.sleep(5)
            if info["identifier"] in {p["identifier"] for p in device.profiles()}:
                approved = True
                break
        if approved:
            ui.ok(f"profile installed: {info['name']}")
            report["installed"].append(info["name"])
        else:
            report["pending"].append(info["name"])
            if wait:
                ui.warn(f"{info['name']} was not approved in time; run this again to send it again")
            # One pending profile at a time: sending the next would replace this one.
            for later in items[items.index(item) + 1:]:
                report["pending"].append(str(later["path"].name))
            break
    return report
