"""Assertions and canned device data for the ios-setup suite.

Nothing here is a real device, person or account: the phone is `testphone`,
its identifier is all zeros, and apps are under com.example.
"""
import io
import json
import os
import plistlib
import shutil
import sys
import zipfile
from pathlib import Path

from iossetup.device import pick_device
from iossetup.manifest import load
from iossetup.util import Runner, SetupError, Tools, Ui

W = Path(os.environ["W"])
STUB = W / "stub"
SETUP = W / "setup"
REPO = Path(os.environ["REPO"])
UDID = "00000000-0000000000000001"
NAME = "testphone"

_passed = 0
_failed = 0


# ── Assertions ──────────────────────────────────────────────────────────────
def check(what, condition, detail=""):
    global _passed, _failed
    if condition:
        _passed += 1
        print(f"PASS  {what}")
    else:
        _failed += 1
        print(f"FAIL  {what}" + (f" -- {detail}" if detail != "" else ""))


def equal(what, got, want):
    check(what, got == want, f"want {want!r}, got {got!r}")


def refuses(what, fn, *needles):
    """fn must raise SetupError naming every needle: the message is the part a
    person acts on."""
    try:
        fn()
    except SetupError as exc:
        check(what, all(n in str(exc) for n in needles), f"message was: {exc}")
    except Exception as exc:  # a traceback for a user's mistake is the failure
        check(what, False, f"{type(exc).__name__}: {exc}")
    else:
        check(what, False, "nothing was raised")


def done():
    print(f"{_passed} passed, {_failed} failed")
    sys.exit(1 if _failed else 0)


# ── The device the stubs describe ───────────────────────────────────────────
def usb_entry(udid=UDID, name=NAME, product="iPhone16,1", connection="USB"):
    return {"UniqueDeviceID": udid, "DeviceName": name, "ProductType": product,
            "ProductVersion": "27.4", "ConnectionType": connection}


def app(name, version="1.0", kind="User", signer="Apple iPhone OS Application Signing"):
    return {"ApplicationType": kind, "CFBundleDisplayName": name,
            "CFBundleShortVersionString": version, "SignerIdentity": signer}


def put(name, value):
    STUB.mkdir(parents=True, exist_ok=True)
    (STUB / name).write_text(json.dumps(value))


def seed(apps=None, icon=None, devices=None, encrypted=True, profiles=None, icloud=True, computer_backup=None):
    put("usbmux.json", [usb_entry()] if devices is None else devices)
    put("apps.json", apps or {})
    put("icon.json", icon or [[], []])
    put("lockdown.json", {
        "com.apple.disk_usage": {"TotalDataCapacity": 128 * 10**9, "TotalDataAvailable": 64 * 10**9},
        "com.apple.mobile.backup": {"WillEncrypt": encrypted, "CloudBackupEnabled": icloud,
                                    # Absent until a computer has backed the device up.
                                    **({} if computer_backup is None else {"LastiTunesBackupDate": computer_backup})},
    })
    if profiles is not None:
        put("profiles.json", profiles)


def mark_stub(name):
    (STUB / name).write_text("")


def clear_marks():
    for path in list(STUB.glob("works-*")) + list(STUB.glob("lies-*")):
        path.unlink()


def calls(tool=None):
    path = STUB / "calls.jsonl"
    if not path.is_file():
        return []
    rows = [json.loads(line) for line in path.read_text().splitlines()]
    return [r for r in rows if tool is None or r["tool"] == tool]


def clear_calls():
    (STUB / "calls.jsonl").unlink(missing_ok=True)


def changes():
    """Every logged call that would have altered the device or started code
    on it. What is left is reading."""
    verbs = (["apps", "install"], ["apps", "push"], ["apps", "uninstall"], ["profile", "install"],
             ["springboard", "state", "set"], ["usbmux", "forward"], ["developer"], ["afc", "push"])
    found = []
    for row in calls():
        tool, argv = row["tool"], row["argv"]
        if tool == "pymobiledevice3":
            if any(argv[:len(v)] == v for v in verbs):
                found.append(row)
        elif tool in ("ideviceinstaller", "ios", "xcrun", "helper-python", "ipatool", "signing-import", "codesign"):
            found.append(row)
    return found


# ── Objects under test ──────────────────────────────────────────────────────
def ui(interactive=False):
    return Ui(stream=io.StringIO(), interactive=interactive)


def device(dry_run=False, out=None):
    out = out or ui()
    return pick_device(Runner(out, dry_run=dry_run), Tools()), out


def manifest(owner, dev=None, base=None):
    """Write `owner` as the scratch manifest and load it, without the shipped
    base unless one is given, so a test sees only what it declares."""
    SETUP.mkdir(parents=True, exist_ok=True)
    (SETUP / "manifest.json").write_text(json.dumps(owner))
    env = dict(os.environ)
    env["IOS_SETUP_BASE"] = str(base) if base else str(W / "no-base.json")
    return load(SETUP, dev.identity() if dev else None, env)


def ipa(path, bundle_id, version="1.0", name="Example"):
    path = Path(path)
    path.parent.mkdir(parents=True, exist_ok=True)
    info = {"CFBundleIdentifier": bundle_id, "CFBundleShortVersionString": version, "CFBundleDisplayName": name}
    with zipfile.ZipFile(path, "w") as archive:
        archive.writestr("Payload/Example.app/Info.plist", plistlib.dumps(info))
        archive.writestr("Payload/Example.app/PlugIns/Share.appex/Info.plist", plistlib.dumps({}))
    return path


def fresh(*names):
    """Remove scratch folders between cases."""
    for name in names:
        shutil.rmtree(W / name, ignore_errors=True)
