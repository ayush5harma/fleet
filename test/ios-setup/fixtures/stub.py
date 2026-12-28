#!/usr/bin/env python3
"""Every external tool of ios-setup, as one stub that acts by its own name.

It answers from the files under $IOS_SETUP_STUB and appends each invocation to
calls.jsonl there, so a test can say what was called and what was not. An
install succeeds only when the test left `works-<tool>`; `lies-<tool>` makes
the tool exit 0 and install nothing, which is why ios-setup asks the device.
"""
import json
import os
import plistlib
import shutil
import sys
import zipfile
from pathlib import Path

STUB = Path(os.environ["IOS_SETUP_STUB"] if "IOS_SETUP_STUB" in os.environ else os.environ["W"] + "/stub")
TOOL = os.path.basename(sys.argv[0])
ARGS = sys.argv[1:]


def log():
    with open(STUB / "calls.jsonl", "a") as handle:
        handle.write(json.dumps({"tool": TOOL, "argv": ARGS,
                                 "udid": os.environ.get("PYMOBILEDEVICE3_UDID")}) + "\n")


def canned(name, default=None):
    path = STUB / name
    if not path.is_file():
        if default is None:
            sys.exit(f"stub: no {name}")
        return default
    return json.loads(path.read_text())


def say(value):
    print(json.dumps(value))
    sys.exit(0)


def install(ipa):
    if (STUB / f"lies-{TOOL}").exists():
        sys.exit(0)
    if not (STUB / f"works-{TOOL}").exists():
        print(f"stub: {TOOL} refused the install", file=sys.stderr)
        sys.exit(1)
    with zipfile.ZipFile(ipa) as archive:
        name = next(n for n in archive.namelist() if n.endswith(".app/Info.plist") and n.count("/") == 2)
        info = plistlib.loads(archive.read(name))
    apps = canned("apps.json")
    apps[info["CFBundleIdentifier"]] = {
        "ApplicationType": "User", "CFBundleDisplayName": info.get("CFBundleDisplayName"),
        "CFBundleShortVersionString": info.get("CFBundleShortVersionString"),
    }
    (STUB / "apps.json").write_text(json.dumps(apps))
    sys.exit(0)


def pymobiledevice3():
    if ARGS == ["usbmux", "list"]:
        say(canned("usbmux.json", []))
    if ARGS == ["apps", "list", "--type", "Any"]:
        say(canned("apps.json"))
    if ARGS == ["springboard", "state", "get"]:
        say(canned("icon.json"))
    if ARGS == ["profile", "list"]:
        say(canned("profiles.json", {"OrderedIdentifiers": [], "ProfileMetadata": {}}))
    if ARGS[:2] == ["lockdown", "get"]:
        value = canned("lockdown.json", {})
        for key in ARGS[2:]:
            if key not in value:
                sys.exit(f"stub: lockdown has no {key}")
            value = value[key]
        say(value)
    if ARGS == ["amfi", "developer-mode-status"]:
        say(not (STUB / "developer-mode-off").exists())
    # The device's media folder, for a test that keeps media.json.
    if ARGS[:1] == ["afc"] and (STUB / "media.json").is_file():
        files = canned("media.json")
        if ARGS == ["afc", "ls", "/"]:
            print("\n".join(["/"] + ["/" + name for name in files]))
            sys.exit(0)
        if ARGS[1] == "push":
            if (STUB / "afc-push-fails").exists():
                sys.exit("stub: the push was refused")
            (STUB / "media.json").write_text(json.dumps(files + [ARGS[3]]))
            sys.exit(0)
    if ARGS[:2] == ["apps", "install"]:
        install(ARGS[2])
    if ARGS[:2] == ["apps", "push"]:
        local = Path(ARGS[3])
        shutil.copyfile(local, STUB / "pushed")
        (STUB / "push.json").write_text(json.dumps({
            "local": str(local), "file_mode": local.stat().st_mode & 0o777,
            "dir_mode": local.parent.stat().st_mode & 0o777}))
        sys.exit(1 if (STUB / "push-fails").exists() else 0)
    if ARGS[:2] == ["apps", "pull"]:
        if not (STUB / "result.json").is_file():
            sys.exit("stub: no such file on the device")
        shutil.copyfile(STUB / "result.json", ARGS[4])
        sys.exit(0)
    if ARGS[:2] == ["profile", "install"]:
        shutil.copyfile(ARGS[2], STUB / "profile-sent")
        sys.exit(0)
    sys.exit(f"stub: unexpected pymobiledevice3 call {ARGS}")


def helper():
    """Stands in for pymobiledevice3's Python running pmd3_helper.py."""
    command = ARGS[1]
    request = json.load(sys.stdin)
    (STUB / f"helper-{command}.json").write_text(json.dumps(request))
    if command == "set-icon-state":
        payload = request["payload"]
        (STUB / "icon.json").write_text(json.dumps([payload["buttonBar"]] + payload["iconLists"]))
        say({"ok": True, "answered": "none"})
    if command == "backup":
        folder = Path(request["directory"]) / request["udid"]
        folder.mkdir(parents=True, exist_ok=True)
        with open(folder / "Status.plist", "wb") as handle:
            plistlib.dump({"SnapshotState": "finished"}, handle)
        with open(folder / "Manifest.plist", "wb") as handle:
            plistlib.dump({"IsEncrypted": True, "Lockdown": {"ProductVersion": "27.4"}}, handle)
        (folder / "blob").write_bytes(os.urandom(64 * 1024))
        print("progress 50")
    elif command == "restore":
        found = (Path(request["directory"]) / request["source"] / "Manifest.plist").is_file()
        if not found:
            say({"ok": False, "error": "nothing was unpacked"})
    say({"ok": True})


def main():
    log()
    if TOOL == "pymobiledevice3":
        pymobiledevice3()
    if TOOL == "helper-python":
        helper()
    if TOOL == "ideviceinstaller" and ARGS[2:3] == ["install"]:
        install(ARGS[3])
    if TOOL == "ios" and ARGS[:1] == ["install"]:
        install(ARGS[1].split("=", 1)[1])
    if TOOL == "xcrun" and ARGS[:4] == ["devicectl", "device", "install", "app"]:
        install(ARGS[-1])
    if TOOL == "xcrun" and ARGS[:4] == ["devicectl", "device", "process", "launch"]:
        sys.exit(0)
    if TOOL == "security" and ARGS[:3] == ["cms", "-D", "-i"]:
        sys.stdout.write(Path(ARGS[3]).read_text())
        sys.exit(0)
    if TOOL == "osascript":
        say(canned("accounts.json", []))
    if TOOL == "defaults":
        sys.exit(1)
    sys.exit(f"stub: {TOOL} is not expected to be run here")


main()
