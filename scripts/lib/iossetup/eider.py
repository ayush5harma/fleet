"""Hand the same setup to Eider on the device.

Eider (github.com/ayush5harma/eider) installs and updates sideloaded apps on
the device itself. After this Mac has installed the custom apps, Eider is
given what it needs to carry on alone: the sources, the signing certificate
with its profile, and which installed app came from which source, so its
Updates tab follows them from the first launch.

The hand-over is one file, EiderSetup.json, placed in Eider's Documents over
USB. Eider reads it on launch, deletes it whether or not the import worked,
and writes EiderSetup.result.json, which holds no secret. The file carries
the certificate and its password, so on this side it exists only inside a
private temporary folder for the seconds the copy takes.
"""
from __future__ import annotations

import base64
import datetime
import json
import shutil
import tempfile
import time
from pathlib import Path
from typing import Any, Dict, List, Optional

from . import secrets
from .device import Device
from .manifest import Manifest
from .signing import certificates_dir, decode_profile
from .util import SetupError, Ui, ensure_local, expand, variables

SETUP_NAME = "EiderSetup.json"
RESULT_NAME = "EiderSetup.result.json"
# An app's shared folder is reached from its container's root, where only
# Documents can be read: `/` is refused and `/Documents` lists (measured on
# iOS 27.4, 2026-12-26). So the remote paths carry the folder.
REMOTE = "Documents/"


def _b64(path: Path) -> str:
    ensure_local(path)
    return base64.b64encode(path.read_bytes()).decode("ascii")


def _stamp(text: Any) -> float:
    try:
        return datetime.datetime.fromisoformat(str(text).replace("Z", "+00:00")).timestamp()
    except ValueError:
        return 0.0


def certificate(manifest: Manifest, device: Device, ui: Ui, env=None) -> Optional[Dict[str, Any]]:
    """The certificate entry, or None with the reason printed. A folder with
    several .p12 files is not guessed at: the manifest names the one."""
    values = variables(manifest.folder, env)
    options = manifest["eider"]
    signing = manifest["signing"]
    folder = certificates_dir(manifest, env)
    named = options.get("certificate") or {}
    p12 = expand(named["p12"], values, manifest.folder) if named.get("p12") else None
    provision = expand(named["provision"], values, manifest.folder) if named.get("provision") else None
    # A mistyped name, or a file the cloud drive has not delivered: said, so
    # that it does not end the whole run as an unhandled read error.
    for field, path in (("p12", p12), ("provision", provision)):
        if path is not None and not path.is_file():
            ui.todo(f"Eider's certificate not handed over: eider.certificate.{field} names no file ({path})")
            return None
    if p12 is None:
        found = sorted(folder.glob("*.p12")) if folder and folder.is_dir() else []
        if len(found) != 1:
            ui.todo(f"Eider's certificate not handed over: {len(found)} .p12 file(s) in the certificates folder; "
                    "name one in eider.certificate.p12")
            return None
        p12 = found[0]
    if provision is None:
        best = None
        for path in sorted(folder.glob("*.mobileprovision")) if folder and folder.is_dir() else []:
            try:
                profile = decode_profile(path, device.runner, device.tools)
            except SetupError:
                continue
            if profile.expired() or not profile.covers_device(device.udid):
                continue
            # A wildcard profile signs any app, which is what Eider needs it for.
            rank = (profile.app_id.endswith(".*"), str(profile.expires))
            if best is None or rank > best[0]:
                best = (rank, path)
        if best is None:
            ui.todo("Eider's certificate not handed over: no unexpired profile in the certificates folder names this device")
            return None
        provision = best[1]
    password = secrets.lookup("SIGNING_P12_PASSWORD", device.runner, env)
    if password is None:
        ui.todo("Eider's certificate not handed over: its password is not available; "
                + secrets.how_to_store("SIGNING_P12_PASSWORD"))
        return None
    return {"p12": _b64(p12), "password": password, "provision": _b64(provision), "default": True}


def build(manifest: Manifest, device: Device, ui: Ui, origins: List[Dict[str, str]], env=None) -> Dict[str, Any]:
    setup: Dict[str, Any] = {"format": "eider-setup", "version": 1}
    if manifest.get("sources"):
        setup["sources"] = list(manifest["sources"])
    cert = certificate(manifest, device, ui, env)
    if cert:
        setup["certificates"] = [cert]
    pairing = manifest["eider"].get("pairing_file")
    if pairing:
        path = expand(pairing, variables(manifest.folder, env), manifest.folder)
        if path.is_file():
            setup["pairingFile"] = _b64(path)
        else:
            ui.warn(f"eider.pairing_file: no file at {path}")
    if origins:
        setup["origins"] = origins
    return setup


def summarise(result: Dict[str, Any], ui: Ui) -> bool:
    ok = bool(result.get("ok"))
    for key, noun in (("sources", "source"), ("certificates", "certificate"), ("origins", "app record")):
        section = result.get(key) or {}
        added, present, failed = (section.get(k) or [] for k in ("added", "present", "failed"))
        if added or present or failed:
            ui.info(f"Eider: {len(added)} {noun}(s) added, {len(present)} already there, {len(failed)} failed")
        for item in failed:
            ui.warn(f"Eider could not import {noun} {item.get('item')}: {item.get('reason')}")
    if result.get("pairing") and result["pairing"] != "absent":
        ui.info(f"Eider: pairing file {result['pairing']}")
    if not ok and result.get("error"):
        ui.warn(f"Eider reported: {result['error']}")
    return ok


def run(manifest: Manifest, device: Device, ui: Ui, origins: List[Dict[str, str]], env=None,
        wait: float = 120.0) -> Optional[bool]:
    """None when nothing was handed over, else whether Eider confirmed it."""
    options = manifest["eider"]
    bundle = options.get("bundle_id")
    if not options.get("handover"):
        ui.info("Eider hand-over is off (eider.handover)")
        return None
    if device.installed_version(bundle) is None:
        ui.todo(f"Eider ({bundle}) is not on the device; add it to `apps` so it is installed first",
                "install Eider, then run `ios-setup --only eider`")
        return None
    if device.runner.dry_run:
        ui.would(f"hand Eider {len(manifest.get('sources', []))} source(s), the signing certificate with its profile, "
                 f"and {len(origins)} app record(s)")
        return None
    setup = build(manifest, device, ui, origins, env)
    if set(setup) <= {"format", "version"}:
        ui.info("nothing to hand to Eider")
        return None
    started = time.time()
    private = Path(tempfile.mkdtemp(prefix="ios-setup-eider."))
    try:
        local = private / SETUP_NAME
        local.touch(mode=0o600)
        local.write_text(json.dumps(setup))
        result = device.pmd3("apps", "push", bundle, str(local), REMOTE + SETUP_NAME, "--documents", timeout=120)
        if not result.ok:
            ui.fail(f"could not copy the setup file to Eider: {result.tail(2)}")
            return False
    finally:
        shutil.rmtree(private, ignore_errors=True)
    xcrun = device.tools.find("xcrun")
    if xcrun:
        # Eider reads the file when it launches or comes to the front, so
        # one already in front is ended and started again. It answers after
        # it has fetched the sources, which is why the wait below is long.
        device.runner.read([xcrun, "devicectl", "device", "process", "launch", "--device", device.udid,
                            "--terminate-existing", bundle], timeout=60)
    answer = Path(tempfile.mkdtemp(prefix="ios-setup-eider-result."))
    try:
        deadline = time.monotonic() + wait
        while time.monotonic() < deadline:
            time.sleep(3)
            pulled = device.pmd3("apps", "pull", bundle, REMOTE + RESULT_NAME, str(answer / RESULT_NAME), "--documents", timeout=60)
            if pulled.ok and (answer / RESULT_NAME).is_file():
                try:
                    data = json.loads((answer / RESULT_NAME).read_text())
                except ValueError:
                    continue
                # A result left by an earlier hand-over is not this one's.
                if data.get("format") == "eider-setup-result" and _stamp(data.get("importedAt")) >= started - 120:
                    confirmed = summarise(data, ui)
                    (ui.ok if confirmed else ui.warn)("Eider imported the setup" if confirmed else "Eider imported the setup in part")
                    return confirmed
    finally:
        shutil.rmtree(answer, ignore_errors=True)
    # Eider removes the file once it has read it. It has not answered, so the file
    # with the certificate and its password may still be there, where a paired
    # computer or a device backup can read it: an empty one takes its place.
    private = Path(tempfile.mkdtemp(prefix="ios-setup-eider."))
    try:
        blank = private / SETUP_NAME
        blank.write_text(json.dumps({"format": setup["format"], "version": setup["version"]}))
        cleared = device.pmd3("apps", "push", bundle, str(blank), REMOTE + SETUP_NAME, "--documents", timeout=120).ok
    finally:
        shutil.rmtree(private, ignore_errors=True)
    if not cleared:
        ui.warn(f"{SETUP_NAME}, with the signing certificate in it, is still in Eider's files on the device")
    ui.todo("Eider did not answer: unlock the device, open Eider, and run this step again while it is in front",
            "open Eider on the device and run `ios-setup --only eider` with it in front")
    return False
