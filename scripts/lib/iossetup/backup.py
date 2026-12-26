"""An encrypted backup of the device, kept in a cloud-synced folder, and the
restore that brings a wiped device back.

The backup is the only thing that returns app data, most of Settings, the
Home Screen with its gaps and hidden pages, the Today View, widget
configurations and the App Store apps themselves. Everything else this tool
does is the part a backup cannot carry or that should be redone from a
declared list.

A cloud-synced folder is a poor place for a live backup: it is tens of
thousands of small files that a sync client uploads one by one and may hand
back as a read error while it does. So the backup is made on local disk, then
packed into a few large parts, each with its SHA-256, and the parts are copied
to the folder and read back. The file that names the parts, backup.json, is
written last: a folder without it is an unfinished copy and is never restored
from.

Only an encrypted backup is copied anywhere: it holds the keychain, Health
data and every app's files. Encryption is the device's own (the password is
set on the device once and the device encrypts before anything leaves it).
"""
from __future__ import annotations

import hashlib
import json
import os
import plistlib
import shutil
import subprocess
import time
from pathlib import Path
from typing import Any, Dict, List, Optional

from . import secrets
from .device import Device
from .manifest import Manifest
from .util import (CLOUD_BYTES_PER_SECOND, SetupError, Ui, cache_dir, ensure_local, expand, read_json, read_paths_env,
                   variables, write_json)

FORMAT = "ios-setup-backup"
BLOCK = 1 << 20


def destination(manifest: Manifest, env: Optional[Dict[str, str]] = None) -> Path:
    env = env if env is not None else dict(os.environ)
    declared = manifest["backup"].get("dir")
    if declared:
        return expand(declared, variables(manifest.folder, env), manifest.folder)
    for candidate in (env.get("IOS_SETUP_BACKUP_DIR"), read_paths_env(env.get("SC_PATHS_ENV")).get("SC_IOS_BACKUP_DIR")):
        if candidate:
            return Path(os.path.expanduser(candidate))
    raise SetupError("no backup folder is declared: set backup.dir in the manifest "
                     "(on a fleet Mac, sc.iosSetup.backupDir declares it)")


def stage_dir(env: Optional[Dict[str, str]] = None) -> Path:
    return cache_dir(env) / "backup"


def sets(root: Path) -> List[Dict[str, Any]]:
    """Finished backup sets under `root`, newest first. A set is a folder
    holding a backup.json of this format; anything else is not ours."""
    found = []
    if not root.is_dir():
        return found
    for device_dir in sorted(p for p in root.iterdir() if p.is_dir()):
        for folder in sorted((p for p in device_dir.iterdir() if p.is_dir()), reverse=True):
            index = folder / "backup.json"
            try:
                data = read_json(index) if index.is_file() else None
            except SetupError:
                data = None
            if isinstance(data, dict) and data.get("format") == FORMAT:
                data["folder"] = folder
                found.append(data)
    found.sort(key=lambda d: d.get("created", ""), reverse=True)
    return found


def _read_with_retry(path: Path, attempts: int = 4):
    """Yield the file in blocks. A cloud folder can refuse a read while its
    client is busy with the file (EDEADLK from one sync client, measured
    2026-12-25), so a failed pass is repeated from the start after a pause."""
    last: Optional[OSError] = None
    for attempt in range(attempts):
        try:
            digest = hashlib.sha256()
            with open(path, "rb") as handle:
                for block in iter(lambda: handle.read(BLOCK), b""):
                    digest.update(block)
            return digest.hexdigest()
        except OSError as exc:
            last = exc
            time.sleep(5 * (attempt + 1))
    raise SetupError(f"cannot read back {path.name}: {last.strerror if last else 'unknown error'}")


def status(device: Device) -> Dict[str, Any]:
    """What the device says about its backups, over USB."""
    info = device.lockdown_value("", "com.apple.mobile.backup")
    if not isinstance(info, dict):
        return {"encrypted": None, "icloud": None, "last_computer_backup": None}
    return {"encrypted": bool(info.get("WillEncrypt")), "icloud": info.get("CloudBackupEnabled"),
            "last_computer_backup": info.get("LastiTunesBackupDate")}


def _helper(device: Device, command: str, request: Dict[str, Any], ui: Ui, label: str) -> None:
    python = device.tools.pmd3_python()
    if not python:
        raise SetupError("cannot find the Python that pymobiledevice3 runs in; set IOS_SETUP_PMD3_PYTHON to it")
    helper = str(Path(__file__).with_name("pmd3_helper.py"))
    shown = [-1]

    def on_line(line: str) -> None:
        if line.startswith("progress "):
            try:
                percent = int(line.split()[1])
            except (IndexError, ValueError):
                return
            if percent >= shown[0] + 10:
                shown[0] = percent
                ui.info(f"{label}: {percent}%")

    result = device.runner.stream([python, helper, command], on_line, input=json.dumps(request))
    try:
        answer = json.loads(result.out.strip().splitlines()[-1])
    except (ValueError, IndexError):
        raise SetupError(f"{label} did not finish: {result.tail() or 'no output'}")
    if not answer.get("ok"):
        raise SetupError(f"{label} failed: {answer.get('error', 'unknown error')}")


def check_local(stage: Path, udid: str) -> Dict[str, Any]:
    """Proof that what is on disk is a finished, encrypted backup."""
    folder = stage / udid
    try:
        with open(folder / "Status.plist", "rb") as handle:
            state = plistlib.load(handle)
        with open(folder / "Manifest.plist", "rb") as handle:
            manifest = plistlib.load(handle)
    except (OSError, plistlib.InvalidFileException) as exc:
        raise SetupError(f"the backup in {folder} is incomplete ({exc})") from exc
    if state.get("SnapshotState") != "finished":
        raise SetupError(f"the backup did not finish (state: {state.get('SnapshotState')})")
    lockdown = manifest.get("Lockdown") or {}
    return {"encrypted": bool(manifest.get("IsEncrypted")), "os": lockdown.get("ProductVersion"),
            "product_type": lockdown.get("ProductType"), "name": lockdown.get("DeviceName")}


def pack(stage: Path, udid: str, out: Path, part_bytes: int, tar: str, ui: Ui) -> List[Dict[str, Any]]:
    """tar the backup folder into `out` as parts of at most `part_bytes`."""
    out.mkdir(parents=True, exist_ok=True)
    proc = subprocess.Popen([tar, "-cf", "-", "-C", str(stage), udid], stdout=subprocess.PIPE, stderr=subprocess.PIPE)
    assert proc.stdout is not None
    parts: List[Dict[str, Any]] = []
    handle = None
    digest = hashlib.sha256()
    size = 0
    try:
        while True:
            block = proc.stdout.read(BLOCK)
            if not block:
                break
            while block:
                if handle is None:
                    name = f"part-{len(parts):04d}.tar"
                    handle = open(out / (name + ".partial"), "wb")
                    digest, size = hashlib.sha256(), 0
                room = part_bytes - size
                piece, block = block[:room], block[room:]
                handle.write(piece)
                digest.update(piece)
                size += len(piece)
                if size >= part_bytes:
                    handle.close()
                    handle = None
                    name = f"part-{len(parts):04d}.tar"
                    os.replace(out / (name + ".partial"), out / name)
                    parts.append({"name": name, "size": size, "sha256": digest.hexdigest()})
                    ui.info(f"copied part {len(parts)} ({size // (1 << 20)} MB)")
        if handle is not None:
            handle.close()
            handle = None
            name = f"part-{len(parts):04d}.tar"
            os.replace(out / (name + ".partial"), out / name)
            parts.append({"name": name, "size": size, "sha256": digest.hexdigest()})
    except OSError as exc:
        raise SetupError(f"packing the backup failed: {exc.strerror or exc} ({out})") from exc
    finally:
        if handle is not None:
            handle.close()
        # Closed before waiting: after a failed write tar is still writing, and
        # it would block on the full pipe for ever.
        proc.stdout.close()
        errors = proc.stderr.read().decode("utf-8", "replace") if proc.stderr else ""
        code = proc.wait()
    if code != 0 or not parts:
        raise SetupError(f"packing the backup failed: {errors.strip().splitlines()[-1] if errors.strip() else 'tar wrote nothing'}")
    return parts


def verify_set(folder: Path, parts: List[Dict[str, Any]]) -> None:
    for part in parts:
        path = folder / part["name"]
        if not path.is_file() or path.stat().st_size != part["size"]:
            raise SetupError(f"{part['name']} is missing or the wrong size in {folder}")
        if _read_with_retry(path) != part["sha256"]:
            raise SetupError(f"{part['name']} in {folder} does not match its SHA-256")


def prune(root: Path, udid: str, keep: int, ui: Ui) -> None:
    mine = [s for s in sets(root) if s.get("udid") == udid]
    for old in mine[max(1, keep):]:
        folder: Path = old["folder"]
        # Only a folder this tool finished, and only its own files, is removed.
        for part in old.get("parts", []):
            (folder / part["name"]).unlink(missing_ok=True)
        (folder / "backup.json").unlink(missing_ok=True)
        try:
            folder.rmdir()
        except OSError:
            pass
        ui.info(f"removed the older backup {folder.name}")


def run(manifest: Manifest, device: Device, ui: Ui, env: Optional[Dict[str, str]] = None) -> Optional[Path]:
    options = manifest["backup"]
    root = destination(manifest, env)
    stage = stage_dir(env)
    have = status(device)
    if have["encrypted"] is None:
        raise SetupError("could not read from the device whether its backups are encrypted; unlock it and run this again")
    need = device.free_space()
    used = (need["total"] - need["free"]) if need else None
    if device.runner.dry_run:
        size = f" (up to {used // (1 << 30)} GB)" if used else ""
        ui.would(f"back up {device.name}{size} to {stage}, encrypted by the device")
        ui.would(f"pack it into parts of {options['part_size_mb']} MB under {root / device.udid}, and read them back")
        if not have["encrypted"]:
            ui.would("turn on backup encryption on the device first (it asks for the passcode)")
        return None
    if not root.parent.exists():
        raise SetupError(f"the backup folder's parent does not exist: {root.parent} (is the cloud drive mounted?)")
    stage.mkdir(parents=True, exist_ok=True)
    request: Dict[str, Any] = {"udid": device.udid, "directory": str(stage), "full": not (stage / device.udid).is_dir()}
    if not have["encrypted"]:
        password = secrets.lookup("IOS_BACKUP_PASSWORD", device.runner, env)
        if not password:
            raise SetupError("backup encryption is off on the device and no password is available to turn it on; "
                             + secrets.how_to_store("IOS_BACKUP_PASSWORD"))
        if not ui.ask("Backup encryption is off on this device. Turn it on with the stored password? "
                      "The device will ask for its passcode.", default=False):
            raise SetupError("backup not made: an unencrypted backup is never copied to a cloud folder")
        request.update(enable_encryption=True, password=password)
    if used is not None:
        free = shutil.disk_usage(stage).free
        if request["full"] and free < used:
            ui.warn(f"this Mac has {free // (1 << 30)} GB free and the device holds up to {used // (1 << 30)} GB; "
                    "the backup may not fit")
    ui.info("backing up; keep the device unlocked and connected")
    _helper(device, "backup", request, ui, "backup")
    facts = check_local(stage, device.udid)
    if not facts["encrypted"]:
        raise SetupError("the backup on disk is not encrypted; it stays on this Mac and is not copied")
    created = time.strftime("%Y%m%d-%H%M%S")
    folder = root / device.udid / created
    tar = device.tools.need("tar", "it packs the backup")
    ui.info(f"packing into {folder}")
    try:
        parts = pack(stage, device.udid, folder, int(options.get("part_size_mb") or 2048) * (1 << 20), tar, ui)
        verify_set(folder, parts)
    except BaseException:
        # Control-C included. Nothing else ever removes a set without a
        # backup.json: prune cannot tell one from a set another Mac is still
        # uploading. The backup itself is still in `stage`.
        shutil.rmtree(folder, ignore_errors=True)
        raise
    write_json(folder / "backup.json", {
        "format": FORMAT, "version": 1, "created": created, "udid": device.udid, "name": device.name,
        "product_type": device.product_type, "os": device.os_version, "encrypted": True, "parts": parts,
    })
    ui.ok(f"backup saved and read back: {len(parts)} part(s), {sum(p['size'] for p in parts) // (1 << 20)} MB, {folder}")
    ui.info("the cloud client uploads it from here; let it finish before relying on it from another Mac")
    prune(root, device.udid, int(options.get("keep", 1)), ui)
    if not options.get("keep_local"):
        shutil.rmtree(stage / device.udid, ignore_errors=True)
    return folder


def restore(manifest: Manifest, device: Device, ui: Ui, source: Optional[str] = None,
            env: Optional[Dict[str, str]] = None) -> bool:
    """Put a backup set back on the device. Replaces what is on it."""
    options = manifest["backup"]
    if source:
        index = Path(os.path.expanduser(source)) / "backup.json"
        chosen = read_json(index) if index.is_file() else None
        if not isinstance(chosen, dict) or chosen.get("format") != FORMAT:
            raise SetupError(f"{source} is not a finished backup set (no backup.json)")
        chosen["folder"] = index.parent
    else:
        found = sets(destination(manifest, env))
        same = [s for s in found if s.get("udid") == device.udid]
        chosen = (same or found or [None])[0]
        if chosen is None:
            raise SetupError(f"no finished backup set under {destination(manifest, env)}")
    folder: Path = chosen["folder"]
    summary = (f"restore the backup of {chosen.get('name')} ({chosen.get('product_type')}, iOS {chosen.get('os')}, "
               f"made {chosen.get('created')}) onto {device.name}")
    if device.runner.dry_run:
        ui.would(summary + "; this replaces the data and settings on the device")
        return True
    # Every part is on this Mac before the first is read: one that is still in
    # the cloud would otherwise block the check or stop the stream half way. A
    # part is large, so its wait is its size at the slowest speed still waited for.
    for part in chosen["parts"]:
        size = int(part.get("size") or 0)
        ensure_local(folder / part["name"], say=ui.info, wait=max(600.0, size / CLOUD_BYTES_PER_SECOND))
    ui.info("checking the parts")
    verify_set(folder, chosen["parts"])
    if device.os_version and chosen.get("os") and [int(x) for x in str(chosen["os"]).split(".") if x.isdigit()] > \
            [int(x) for x in device.os_version.split(".") if x.isdigit()]:
        raise SetupError(f"the backup is from iOS {chosen['os']} and the device runs {device.os_version}; "
                         "update the device first, a backup does not restore onto an older iOS")
    ui.warn("a restore replaces the data and settings on the device, and needs Find My turned off on it")
    typed = input(f"  Type the device's name ({device.name}) to {summary}: ") if ui.interactive else ""
    if typed.strip() != device.name:
        ui.todo("restore not started (the name was not typed)")
        return False
    password = secrets.lookup("IOS_BACKUP_PASSWORD", device.runner, env)
    if not password:
        raise SetupError("the backup is encrypted and no password is available; " + secrets.how_to_store("IOS_BACKUP_PASSWORD"))
    stage = stage_dir(env) / "restore"
    shutil.rmtree(stage, ignore_errors=True)
    stage.mkdir(parents=True)
    tar = device.tools.need("tar", "it unpacks the backup")
    proc = subprocess.Popen([tar, "-xf", "-", "-C", str(stage)], stdin=subprocess.PIPE, stderr=subprocess.PIPE)
    assert proc.stdin is not None
    try:
        for part in chosen["parts"]:
            with open(folder / part["name"], "rb") as handle:
                shutil.copyfileobj(handle, proc.stdin, BLOCK)
        proc.stdin.close()
    except BrokenPipeError:
        pass
    errors = proc.stderr.read().decode("utf-8", "replace") if proc.stderr else ""
    if proc.wait() != 0:
        shutil.rmtree(stage, ignore_errors=True)
        raise SetupError(f"unpacking the backup failed: {errors.strip().splitlines()[-1] if errors.strip() else 'tar failed'}")
    try:
        ui.info("restoring; the device restarts when it is done")
        _helper(device, "restore", {
            "udid": device.udid, "directory": str(stage), "source": chosen["udid"], "password": password,
            "system": bool(options.get("system", True)), "settings": bool(options.get("settings", True)),
            "reboot": True}, ui, "restore")
    finally:
        shutil.rmtree(stage, ignore_errors=True)
    ui.ok("restore sent; the device finishes it after it restarts, then downloads its App Store apps by itself")
    return True
