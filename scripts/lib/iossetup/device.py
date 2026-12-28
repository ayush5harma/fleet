"""The connected device: finding it and asking it things.

Every question goes through pymobiledevice3's command line, which prints
JSON. Installs have several interchangeable tools (apps.py picks); reads have
one, so that two tools never disagree about what is on the phone.
"""
from __future__ import annotations

import json
import os
from typing import Any, Dict, List, Optional

from .util import Result, Runner, SetupError, Tools, retry

APP_STORE_SIGNER = "Apple iPhone OS Application Signing"
TESTFLIGHT_SIGNER = "TestFlight Beta Distribution"


def device_class(product_type: str) -> str:
    lowered = (product_type or "").lower()
    if lowered.startswith("ipad"):
        return "ipad"
    if lowered.startswith("iphone") or lowered.startswith("ipod"):
        return "iphone"
    return "other"


def parse_json(result: Result, what: str) -> Any:
    """The JSON a tool printed. The tools log warnings before it on some
    versions, so the parse starts at the first bracket."""
    text = result.out
    starts = [i for i in (text.find("{"), text.find("[")) if i >= 0]
    if not result.ok or not starts:
        raise SetupError(f"could not read {what}: {result.tail() or 'no output'}")
    try:
        return json.loads(text[min(starts):])
    except ValueError as exc:
        raise SetupError(f"could not read {what}: the tool's output is not JSON ({exc})") from exc


class Device:
    def __init__(self, udid: str, name: str, product_type: str, os_version: str,
                 runner: Runner, tools: Tools):
        self.udid = udid
        self.name = name
        self.product_type = product_type
        self.os_version = os_version
        self.klass = device_class(product_type)
        self.runner = runner
        self.tools = tools
        self._apps: Optional[Dict[str, Dict[str, Any]]] = None
        self.ignore_records = False  # a dry run or status found them stale (records.check)

    def identity(self) -> Dict[str, str]:
        return {"udid": self.udid, "name": self.name, "class": self.klass}

    def describe(self) -> str:
        return f"{self.name} ({self.product_type}, {self.os_version}, {self.udid[-8:]})"

    # The device is always named through the environment, never guessed from
    # "the one that is plugged in": with two devices connected an unnamed
    # command would act on whichever the tool lists first.
    def env(self) -> Dict[str, str]:
        return {"PYMOBILEDEVICE3_UDID": self.udid}

    def pmd3(self, *args: str, timeout: float = 120) -> Result:
        exe = self.tools.need("pymobiledevice3", "it reads and writes the device")
        return self.runner.read([exe, *args], timeout=timeout, env=self.env())

    def pmd3_act(self, what: str, *args: str, timeout: float = 900) -> Optional[Result]:
        exe = self.tools.need("pymobiledevice3", "it reads and writes the device")
        return self.runner.act(what, [exe, *args], timeout=timeout, env=self.env())

    def apps(self, refresh: bool = False) -> Dict[str, Dict[str, Any]]:
        """Every app the device reports, keyed by bundle identifier."""
        if self._apps is None or refresh:
            def attempt():
                result = self.pmd3("apps", "list", "--type", "Any")
                return result if result.ok else None
            result = retry(attempt) or self.pmd3("apps", "list", "--type", "Any")
            data = parse_json(result, "the installed apps")
            if not isinstance(data, dict):
                raise SetupError("could not read the installed apps: unexpected shape")
            self._apps = data
        return self._apps

    def user_apps(self) -> Dict[str, Dict[str, Any]]:
        return {b: a for b, a in self.apps().items() if a.get("ApplicationType") == "User"}

    def installed_version(self, bundle_id: str, refresh: bool = False) -> Optional[str]:
        app = self.apps(refresh).get(bundle_id)
        if not app:
            return None
        return str(app.get("CFBundleShortVersionString") or app.get("CFBundleVersion") or "")

    def icon_state(self) -> List[Any]:
        data = parse_json(self.pmd3("springboard", "state", "get"), "the Home Screen layout")
        if not isinstance(data, list) or not data:
            raise SetupError("could not read the Home Screen layout: unexpected shape")
        return data

    def profiles(self) -> List[Dict[str, Any]]:
        """Installed configuration profiles as [{identifier, name}]."""
        data = parse_json(self.pmd3("profile", "list"), "the installed profiles")
        found: List[Dict[str, Any]] = []
        order = data.get("OrderedIdentifiers") if isinstance(data, dict) else None
        meta = (data.get("ProfileMetadata") or {}) if isinstance(data, dict) else {}
        for identifier in order or list(meta):
            found.append({"identifier": identifier,
                          "name": (meta.get(identifier) or {}).get("PayloadDisplayName", identifier)})
        return found

    def developer_mode(self) -> Optional[bool]:
        result = self.pmd3("amfi", "developer-mode-status")
        text = result.out.strip().lower()
        if not result.ok or text not in ("true", "false"):
            return None
        return text == "true"

    def lockdown_value(self, key: str, domain: Optional[str] = None) -> Any:
        # `lockdown get [DOMAIN] [KEY]` takes both as positionals, so a key of
        # the global domain cannot be named alone: read the domain, pick it.
        args = ["lockdown", "get"] + ([domain] + ([key] if key else []) if domain else [])
        result = self.pmd3(*args)
        if not result.ok:
            return None
        text = result.out.strip()
        try:
            value = json.loads(text)
        except ValueError:
            return text or None
        if not domain and key and isinstance(value, dict):
            return value.get(key)
        return value

    def free_space(self) -> Optional[Dict[str, int]]:
        """Total and available bytes on the data volume, read over USB."""
        total = self.lockdown_value("TotalDataCapacity", "com.apple.disk_usage")
        free = self.lockdown_value("TotalDataAvailable", "com.apple.disk_usage")
        if isinstance(total, int) and isinstance(free, int) and total > 0:
            return {"total": total, "free": free}
        return None


def list_devices(runner: Runner, tools: Tools) -> List[Device]:
    exe = tools.need("pymobiledevice3", "it finds the connected device")
    result = runner.read([exe, "usbmux", "list"], timeout=60)
    data = parse_json(result, "the connected devices") if result.out.strip() else []
    seen: Dict[str, Device] = {}
    for entry in data if isinstance(data, list) else []:
        udid = entry.get("UniqueDeviceID") or entry.get("Identifier") or entry.get("SerialNumber")
        if not udid:
            continue
        # A device paired for Wi-Fi sync shows up twice. Setup is a USB job:
        # app installs and restores over the network stall on large files.
        usb = str(entry.get("ConnectionType", "")).upper() == "USB"
        if udid in seen and not usb:
            continue
        device = Device(udid, entry.get("DeviceName") or udid, entry.get("ProductType") or "",
                        entry.get("ProductVersion") or "", runner, tools)
        device.usb = usb  # type: ignore[attr-defined]
        seen[udid] = device
    return [d for d in seen.values() if d.klass in ("iphone", "ipad")]


def pick_device(runner: Runner, tools: Tools, wanted: Optional[str] = None) -> Device:
    """The device to act on. `wanted` is a udid, a udid suffix or a device
    name; without it there must be exactly one."""
    wanted = wanted or os.environ.get("IOS_SETUP_DEVICE")
    devices = list_devices(runner, tools)
    if not devices:
        raise SetupError(
            "no iPhone or iPad found. Connect it by cable, unlock it and tap Trust on the device; "
            "`ios-setup doctor` checks the connection")
    if wanted:
        low = wanted.lower()
        hits = [d for d in devices if d.udid.lower() == low or d.udid.lower().endswith(low) or d.name == wanted]
        if len(hits) != 1:
            names = ", ".join(d.describe() for d in devices)
            raise SetupError(f"`{wanted}` names {len(hits)} of the connected devices ({names})")
        return hits[0]
    if len(devices) > 1:
        names = "; ".join(d.describe() for d in devices)
        raise SetupError(f"more than one device is connected ({names}); name one with --device")
    return devices[0]
