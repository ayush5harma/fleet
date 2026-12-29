"""Apps: work out what is missing, fetch it, sign what needs signing, install.

Two families, and they never share a path.

App Store apps are Apple's to deliver. They are installed here only when the
manifest opts in (`appstore.method: "ipatool"`): ipatool downloads each with
the owner's own Apple Account, the way Apple Configurator does. It is off by
default because it is a third party driving Apple's store with the account's
password, and some of its users report their account being disabled afterwards
(github.com/majd/ipatool issues 584 and 627; cause unproven, read 2026-12-25).
With it off, the missing apps are listed with their links, and a restore from
a backup brings them back the ordinary way.

Custom apps (an .ipa in a folder, an address, or an entry of an AltStore-format
source, the format Eider reads) are downloaded, checked against the SHA-256
their source publishes, signed for this device and installed over USB.

Every install is confirmed by asking the device what is installed afterwards.
A tool's exit status alone is never the proof.
"""
from __future__ import annotations

import concurrent.futures
import hashlib
import json
import os
import plistlib
import re
import ssl
import urllib.error
import urllib.parse
import urllib.request
import zipfile
from pathlib import Path
from typing import Any, Dict, List, Optional, Tuple

from .device import APP_STORE_SIGNER, TESTFLIGHT_SIGNER, Device
from .manifest import Manifest
from .signing import Signer, certificates_dir
from .util import (Runner, SetupError, Tools, Ui, cache_dir, ensure_local, expand, is_dataless, read_json,
                   sha256_file, state_dir, version_key, write_json)

SOURCE_CAP = 64 * 1024 * 1024  # the cap Eider puts on a source file
USER_AGENT = "ios-setup"       # generic on purpose: nothing about the owner leaves this Mac


def offline(env: Optional[Dict[str, str]] = None) -> bool:
    return (env if env is not None else os.environ).get("IOS_SETUP_OFFLINE") == "1"


def _tls() -> ssl.SSLContext:
    """Certificate checking is never turned off. A Python built without a
    CA bundle of its own (python.org's, measured 2026-12-25) is pointed at
    the one the system or Nix provides."""
    paths = ssl.get_default_verify_paths()
    if paths.cafile or os.environ.get("SSL_CERT_FILE"):
        return ssl.create_default_context()
    for candidate in (os.environ.get("NIX_SSL_CERT_FILE"), "/etc/ssl/cert.pem", "/etc/ssl/certs/ca-certificates.crt"):
        if candidate and os.path.isfile(candidate):
            return ssl.create_default_context(cafile=candidate)
    return ssl.create_default_context()


def open_url(url: str, timeout: float = 60):
    """https only. file:// is for the test suite, behind a variable no one
    sets by accident."""
    scheme = urllib.parse.urlsplit(url).scheme.lower()
    if scheme == "file" and os.environ.get("IOS_SETUP_ALLOW_FILE_URLS") == "1":
        return urllib.request.urlopen(url, timeout=timeout)
    if scheme != "https":
        raise SetupError(f"refusing {url}: only https addresses are fetched")
    if offline():
        raise SetupError(f"offline (IOS_SETUP_OFFLINE=1): {url} was not fetched")
    request = urllib.request.Request(url, headers={"User-Agent": USER_AGENT})
    return urllib.request.urlopen(request, timeout=timeout, context=_tls())


# ── Sources (AltStore format) ───────────────────────────────────────────────
def listed_family(name: str) -> str:
    """The name an app is listed under, without the dotted versions in it:
    "Facebook (Plus 1.1.6)" and "Facebook (Plus 1.1.5)" are one app, while
    "RyukGram (iOS 15)" and "RyukGram (iOS 16)" are two. Eider's rule for its
    updates is the same one."""
    bare = re.sub(r"\bv?\d+(?:\.\d+)+", " ", name)
    bare = re.sub(r"\(\s*\)", " ", bare)
    return re.sub(r"\s+(?=\))|(?<=\()\s+", "", " ".join(bare.split())).casefold()


def parse_source(data: Any, source_url: str) -> Dict[str, List[Dict[str, Any]]]:
    """bundle id -> its entries in the source's order, each at its newest
    version, from an AltStore-format source. A list, because large sources
    give one id many entries: a release each, and different builds of one app
    (fastsign.dev lists over a hundred for YouTube). Keeping one per id kept
    the LAST, which there is the oldest: YouTube 13 for 21.51 (2026-12-29)."""
    found: Dict[str, List[Dict[str, Any]]] = {}
    if not isinstance(data, dict) or not isinstance(data.get("apps"), list):
        raise SetupError(f"{source_url} is not a source: it has no `apps` list")
    for app in data["apps"]:
        if not isinstance(app, dict) or not app.get("bundleIdentifier"):
            continue
        versions = [v for v in app.get("versions") or [] if isinstance(v, dict) and v.get("downloadURL") and v.get("version")]
        if not versions and app.get("downloadURL") and app.get("version"):
            versions = [{"version": app["version"], "downloadURL": app["downloadURL"], "size": app.get("size"),
                         "sha256": app.get("sha256")}]
        if not versions:
            continue
        newest = max(versions, key=lambda v: version_key(str(v["version"])))
        found.setdefault(app["bundleIdentifier"], []).append({
            "bundle_id": app["bundleIdentifier"], "name": app.get("name") or app["bundleIdentifier"],
            "version": str(newest["version"]), "url": newest["downloadURL"],
            "sha256": (newest.get("sha256") or "").lower() or None, "source_url": source_url,
        })
    return found


def choose_listed(entries: List[Dict[str, Any]], app: Dict[str, Any]) -> Optional[Dict[str, Any]]:
    """The entry to install: the highest version, the first listed on a tie,
    among those the manifest's `source_url` and `listed_as` allow."""
    if app.get("source_url"):
        entries = [e for e in entries if e["source_url"] == app["source_url"]]
    if app.get("listed_as"):
        entries = [e for e in entries if listed_family(e["name"]) == listed_family(app["listed_as"])]
    return max(entries, key=lambda e: version_key(e["version"])) if entries else None


def fetch_source(url: str) -> Dict[str, List[Dict[str, Any]]]:
    try:
        with open_url(url) as response:
            body = response.read(SOURCE_CAP + 1)
    except (urllib.error.URLError, OSError) as exc:
        raise SetupError(f"could not read the source {url}: {getattr(exc, 'reason', exc)}") from exc
    if len(body) > SOURCE_CAP:
        raise SetupError(f"the source {url} is larger than 64 MB")
    try:
        return parse_source(json.loads(body.decode("utf-8")), url)
    except ValueError as exc:
        raise SetupError(f"the source {url} is not JSON: {exc}") from exc


def download(url: str, dest: Path, sha256: Optional[str] = None) -> Path:
    """Fetch `url` to `dest` through a .part file, so a file that exists at
    `dest` is always whole, and check it against `sha256` when one is known."""
    if dest.is_file() and (not sha256 or sha256_file(dest) == sha256.lower()):
        return dest
    dest.parent.mkdir(parents=True, exist_ok=True)
    part = dest.with_name(dest.name + ".part")
    digest = hashlib.sha256()
    try:
        with open_url(url, timeout=120) as response, open(part, "wb") as handle:
            for block in iter(lambda: response.read(1 << 20), b""):
                handle.write(block)
                digest.update(block)
    except (urllib.error.URLError, OSError) as exc:
        part.unlink(missing_ok=True)
        raise SetupError(f"download failed ({url}): {getattr(exc, 'reason', exc)}") from exc
    if sha256 and digest.hexdigest() != sha256.lower():
        part.unlink(missing_ok=True)
        raise SetupError(f"{url}: the download does not match the SHA-256 its source publishes; not installed")
    os.replace(part, dest)
    return dest


def ipa_info(path: Path, say=None) -> Dict[str, str]:
    """Bundle id and version, read from the IPA without unpacking it."""
    ensure_local(path, say=say)
    try:
        with zipfile.ZipFile(path) as archive:
            names = [n for n in archive.namelist()
                     if n.startswith("Payload/") and n.endswith(".app/Info.plist") and n.count("/") == 2]
            if len(names) != 1:
                raise SetupError(f"{path.name} is not an IPA with one app in Payload/")
            info = plistlib.loads(archive.read(names[0]))
    except (zipfile.BadZipFile, OSError, plistlib.InvalidFileException) as exc:
        raise SetupError(f"{path.name} is not a readable IPA ({exc})") from exc
    return {"bundle_id": str(info.get("CFBundleIdentifier", "")),
            "version": str(info.get("CFBundleShortVersionString") or info.get("CFBundleVersion") or ""),
            "name": str(info.get("CFBundleDisplayName") or info.get("CFBundleName") or path.stem)}


def scan_ipa_dirs(dirs: List[Path], ui: Optional[Ui] = None) -> Dict[str, Dict[str, Any]]:
    """bundle id -> the newest .ipa for it under the given folders. A file a
    cloud client has not fetched is asked for first, since nothing but its
    content says which app it is; one that does not arrive is said, because
    left out in silence its app reads as "no .ipa for it"."""
    found: Dict[str, Dict[str, Any]] = {}
    for root in dirs:
        if not root.is_dir():
            continue
        for path in sorted(root.rglob("*.ipa")):
            if len(path.relative_to(root).parts) > 4:
                continue
            waited = is_dataless(path)
            try:
                info = ipa_info(path, say=ui.info if ui else None)
            except SetupError as exc:
                if ui and waited:
                    ui.warn(str(exc))
                continue
            best = found.get(info["bundle_id"])
            if not best or version_key(info["version"]) > version_key(best["version"]):
                found[info["bundle_id"]] = dict(info, path=path)
    return found


# ── App Store facts (Apple's public lookup) ─────────────────────────────────
class Store:
    """Apple's public iTunes lookup, cached on disk. It is asked for one
    bundle identifier or one app id at a time, with no account and a generic
    user agent; IOS_SETUP_OFFLINE=1 turns every question off."""

    def __init__(self, country: str = "us", env: Optional[Dict[str, str]] = None):
        self.country = country
        self.env = env if env is not None else dict(os.environ)
        self.path = state_dir(self.env) / "store-lookup.json"
        try:
            self.cache: Dict[str, Any] = read_json(self.path) if self.path.is_file() else {}
        except SetupError:
            self.cache = {}
        self.dirty = False

    def lookup(self, bundle_id: Optional[str] = None, app_id: Optional[int] = None) -> Optional[Dict[str, Any]]:
        key = f"{self.country}:{bundle_id or app_id}"
        if key in self.cache:
            return self.cache[key]
        if offline(self.env):
            return None
        query = {"country": self.country}
        query.update({"bundleId": bundle_id} if bundle_id else {"id": str(app_id)})
        url = "https://itunes.apple.com/lookup?" + urllib.parse.urlencode(query)
        try:
            with open_url(url, timeout=20) as response:
                results = json.loads(response.read(4 << 20).decode("utf-8")).get("results") or []
        except (urllib.error.URLError, OSError, ValueError, SetupError):
            return None
        entry = None
        if results:
            r = results[0]
            entry = {"id": r.get("trackId"), "bundle_id": r.get("bundleId"), "name": r.get("trackName"),
                     "genre": r.get("primaryGenreName"), "genres": r.get("genres") or [], "price": r.get("price")}
        self.cache[key] = entry
        self.dirty = True
        return entry

    def save(self) -> None:
        if self.dirty:
            write_json(self.path, self.cache)
            self.dirty = False


def store_link(app: Dict[str, Any]) -> str:
    if app.get("id"):
        return f"https://apps.apple.com/app/id{app['id']}"
    return "https://apps.apple.com/search?term=" + urllib.parse.quote(str(app.get("name") or app.get("bundle_id") or ""))


# ── Planning ────────────────────────────────────────────────────────────────
class Item:
    """One app of the manifest, with what has to happen to it."""

    def __init__(self, name: str, app: Dict[str, Any]):
        self.name = name
        self.app = app
        self.bundle_id: str = app.get("bundle_id") or ""
        self.action = "pending"      # present | install | update | pending | failed
        self.reason = ""
        self.installed: Optional[str] = None
        self.available: Optional[str] = None
        self.ipa: Optional[Path] = None
        self.url: Optional[str] = None
        self.sha256: Optional[str] = app.get("sha256")
        self.source_url: Optional[str] = None
        self.source_name: Optional[str] = None   # the name the source lists it under, which Eider matches on
        self.store = app.get("source") == "appstore"


class AppPlan:
    def __init__(self):
        self.items: List[Item] = []

    def by_action(self, action: str) -> List[Item]:
        return [i for i in self.items if i.action == action]


def unfound(plan: AppPlan) -> List[Item]:
    """Wanted apps of the person's own that there is nothing to install from."""
    return [i for i in plan.items if i.action == "pending" and i.app.get("source") in ("custom", "source", "ipa")]


def build_plan(manifest: Manifest, device: Device, ui: Ui, update: bool = False,
               env: Optional[Dict[str, str]] = None) -> AppPlan:
    variables_ = _variables(manifest, env)
    wanted = manifest.apps_for(device.klass)
    installed = device.apps()
    plan = AppPlan()
    needs_sources = any(a["source"] in ("source", "custom") for a in wanted.values())
    source_index: Dict[str, List[Dict[str, Any]]] = {}
    if needs_sources and not offline(env):
        for url in manifest.get("sources", []):
            try:
                for bundle, entries in fetch_source(url).items():
                    source_index.setdefault(bundle, []).extend(entries)
            except SetupError as exc:
                ui.warn(str(exc))
    folders = [expand(d, variables_, manifest.folder) for d in manifest.get("ipa_dirs", [])]
    local_index = scan_ipa_dirs(folders, ui) if any(a["source"] == "custom" for a in wanted.values()) else {}
    store = Store(manifest["appstore"].get("country", "us"), env)

    for name, app in sorted(wanted.items(), key=lambda kv: kv[0].lower()):
        item = Item(name, app)
        source = app["source"]
        try:
            if source == "appstore":
                if not item.bundle_id:
                    found = store.lookup(app_id=app.get("id"))
                    item.bundle_id = (found or {}).get("bundle_id") or ""
                if not item.bundle_id:
                    item.reason = "its bundle identifier is not known yet (offline, or not on this country's store)"
            elif source == "ipa":
                path = expand(app["path"], variables_, manifest.folder)
                if not path.is_file():
                    item.reason = f"no file at {path}"
                else:
                    if app.get("sha256") and sha256_file(path) != str(app["sha256"]).lower():
                        raise SetupError(f"{name}: {path.name} does not match the sha256 in the manifest")
                    info = ipa_info(path)
                    item.ipa, item.available = path, info["version"]
                    item.bundle_id = item.bundle_id or info["bundle_id"]
            elif source == "url":
                item.url = app["url"]
            elif source in ("source", "custom"):
                entry = choose_listed(source_index.get(item.bundle_id, []), app)
                local = local_index.get(item.bundle_id) if source == "custom" else None
                if entry and (not local or version_key(entry["version"]) >= version_key(local["version"])):
                    item.url, item.sha256 = entry["url"], entry["sha256"] or item.sha256
                    item.available = entry["version"]
                elif local:
                    item.ipa, item.available = local["path"], local["version"]
                else:
                    item.reason = ("not listed by any of your sources" if source == "source"
                                   else "no source lists it and no .ipa for it is in ipa_dirs")
                    if app.get("listed_as") or app.get("source_url"):
                        item.reason += " (as its `listed_as` and `source_url` want it)"
                if entry:
                    # Also for an .ipa newer than the source: Eider follows the
                    # source from there on.
                    item.source_url, item.source_name = entry["source_url"], entry["name"]
            elif source == "manual":
                item.reason = app.get("note") or "installed by hand"
        except SetupError as exc:
            item.reason = str(exc)

        if item.bundle_id and item.bundle_id in installed:
            item.installed = device.installed_version(item.bundle_id) or ""
            newer = bool(item.available and version_key(item.available) > version_key(item.installed))
            item.action = "update" if (newer and update and (item.ipa or item.url)) else "present"
        elif source == "appstore":
            if item.reason:
                item.action = "pending"
            elif manifest["appstore"].get("method") == "ipatool":
                item.action = "install"
            else:
                item.action, item.reason = "pending", "App Store installs are off (appstore.method)"
        elif item.ipa or item.url:
            item.action = "install"
        else:
            item.action = "pending"
        plan.items.append(item)
    store.save()
    return plan


def _variables(manifest: Manifest, env: Optional[Dict[str, str]]) -> Dict[str, str]:
    from .util import variables
    return variables(manifest.folder, env)


# ── Installing ──────────────────────────────────────────────────────────────
def _backends(device: Device, ipa: Path, store: bool) -> List[Tuple[str, List[str], Dict[str, str]]]:
    """The install tools to try, in order. ideviceinstaller leads for an App
    Store IPA because it is the one known to hand the store licence inside
    the IPA (SC_Info, iTunesMetadata) to the device's installer."""
    tools = device.tools
    table: Dict[str, Tuple[List[str], Dict[str, str]]] = {}
    exe = tools.find("pymobiledevice3")
    if exe:
        table["pymobiledevice3"] = ([exe, "apps", "install", str(ipa)], device.env())
    exe = tools.find("ideviceinstaller")
    if exe:
        table["ideviceinstaller"] = ([exe, "-u", device.udid, "install", str(ipa)], {})
    exe = tools.find("ios")
    if exe:
        table["go-ios"] = ([exe, "install", f"--path={ipa}", f"--udid={device.udid}"], {})
    exe = tools.find("xcrun")
    if exe and not store:
        table["devicectl"] = ([exe, "devicectl", "device", "install", "app", "--device", device.udid, str(ipa)], {})
    order = (["ideviceinstaller", "pymobiledevice3", "go-ios"] if store
             else ["pymobiledevice3", "ideviceinstaller", "go-ios", "devicectl"])
    return [(name, *table[name]) for name in order if name in table]


def install_ipa(device: Device, ipa: Path, bundle_id: str, ui: Ui, store: bool = False,
                expect_version: Optional[str] = None) -> Optional[str]:
    """Install and confirm. Returns the name of the tool that did it, or None."""
    backends = _backends(device, ipa, store)
    if not backends:
        raise SetupError("no install tool found (pymobiledevice3, ideviceinstaller or go-ios)")
    if device.runner.dry_run:
        ui.would(f"install {ipa.name} ({bundle_id}) with {backends[0][0]}")
        return backends[0][0]
    said: List[str] = []
    for name, argv, env in backends:
        result = device.runner.read(argv, timeout=1800, env=env)
        version = device.installed_version(bundle_id, refresh=True)
        if version is not None and (not expect_version or version_key(version) >= version_key(expect_version)):
            return name
        said.append(f"{name}: {result.tail(2) or 'no error text, but the app is not on the device'}")
    ui.fail(f"{bundle_id} did not install. " + " ; ".join(said))
    return None


class AppStore:
    """ipatool, used only when the manifest opts in."""

    def __init__(self, device: Device, manifest: Manifest, ui: Ui, env: Optional[Dict[str, str]] = None):
        self.device, self.manifest, self.ui = device, manifest, ui
        self.env = env if env is not None else dict(os.environ)
        self.exe = device.tools.find("ipatool")
        self.cache = cache_dir(self.env) / "appstore"

    def signed_in(self) -> bool:
        if not self.exe:
            return False
        result = self.device.runner.read([self.exe, "auth", "info", "--format", "json", "--non-interactive"], timeout=60)
        # ipatool can exit 0 while saying it is not signed in, so the text decides.
        text = (result.out + result.err).lower()
        return result.ok and '"success":true' in text.replace(" ", "") and "error" not in text

    def fetch(self, item: Item) -> Path:
        out = self.cache / f"{item.bundle_id}.ipa"
        out.parent.mkdir(parents=True, exist_ok=True)
        out.unlink(missing_ok=True)
        argv = [self.exe, "download", "--bundle-identifier", item.bundle_id, "--output", str(out), "--purchase",
                "--platform", self.device.klass, "--format", "json", "--non-interactive"]
        result = self.device.runner.read(argv, timeout=3600)
        if not out.is_file() or not zipfile.is_zipfile(out):
            out.unlink(missing_ok=True)
            raise SetupError(f"{item.name}: the App Store download failed ({result.tail(2) or 'no file was written'})")
        return out


def present_origins(plan: AppPlan) -> List[Dict[str, str]]:
    """What Eider is told about the apps that are already on the device and
    that a source lists, so its Updates tab follows them."""
    return [{"bundleIdentifier": i.bundle_id, "name": i.source_name or i.name, "sourceURL": i.source_url,
             "version": i.installed or ""} for i in plan.by_action("present") if i.source_url]


def run(manifest: Manifest, device: Device, ui: Ui, update: bool = False, assume_yes: bool = False,
        env: Optional[Dict[str, str]] = None, plan: Optional[AppPlan] = None) -> Dict[str, Any]:
    """The apps stage. Returns what happened, for the report and for Eider."""
    plan = plan or build_plan(manifest, device, ui, update, env)
    variables_ = _variables(manifest, env)
    report: Dict[str, Any] = {"present": [], "installed": [], "pending": [], "failed": [], "origins": [],
                              "not_found": [i.name for i in unfound(plan)]}
    for item in plan.by_action("present"):
        report["present"].append(item.name)
    ui.info(f"{len(plan.by_action('present'))} of {len(plan.items)} already on the device")

    todo = plan.by_action("install") + plan.by_action("update")
    custom = [i for i in todo if not i.store]
    store_items = [i for i in todo if i.store]
    eider_id = manifest["eider"].get("bundle_id")
    custom.sort(key=lambda i: (i.bundle_id != eider_id, i.name.lower()))

    # ── Custom apps ──
    signer: Optional[Signer] = None
    if custom:
        signing = manifest["signing"]
        cert_dir = certificates_dir(manifest, env)
        profile = expand(signing["profile"], variables_, manifest.folder) if signing.get("profile") else None
        signer = Signer(device.runner, device.tools, cert_dir, signing.get("identity"), profile,
                        signing.get("extensions", "keep-covered"))
    downloads = cache_dir(env) / "ipas"
    signed_dir = cache_dir(env) / "signed" / device.udid
    for item in custom:
        try:
            if item.url:
                if device.runner.dry_run:
                    ui.would(f"download {item.name} {item.available or ''} from {item.url}")
                    ui.would(f"sign and install {item.name} ({item.bundle_id})")
                    report["installed"].append(item.name)
                    continue
                name = hashlib.sha256(item.url.encode()).hexdigest()[:16] + ".ipa"
                item.ipa = download(item.url, downloads / name, item.sha256)
                info = ipa_info(item.ipa)
                if item.bundle_id and info["bundle_id"] != item.bundle_id:
                    raise SetupError(f"{item.name}: the download is {info['bundle_id']}, not {item.bundle_id}")
                item.bundle_id, item.available = info["bundle_id"], item.available or info["version"]
                # An entry that gave only an address is recognised here, once
                # the download says which app it is.
                have = device.installed_version(item.bundle_id)
                if have is not None and (not update or version_key(have) >= version_key(item.available)):
                    report["present"].append(item.name)
                    continue
            assert item.ipa is not None and signer is not None
            to_install = item.ipa
            wants_sign = item.app.get("sign", "auto")
            if wants_sign is True or (wants_sign == "auto" and not signer.ready_for(item.ipa, device.udid)):
                if device.runner.dry_run:
                    try:
                        chosen, _identity = signer.choose(item.bundle_id, device.udid)
                        ui.would(f"sign {item.name} ({item.bundle_id}) for this device with {chosen.name}")
                    except SetupError as exc:
                        ui.warn(f"{item.name} cannot be signed yet: {exc}")
                else:
                    try:
                        signer.choose(item.bundle_id, device.udid)
                    except SetupError:
                        # The certificate may simply not be in the keychain yet.
                        if not signer.import_from_folder():
                            raise
                        signer.choose(item.bundle_id, device.udid)
                    to_install = signed_dir / f"{item.bundle_id}.ipa"
                    used = signer.sign(item.ipa, device.udid, to_install)
                    ui.info(f"signed {item.name} with {used['identity']} ({used['profile']})")
                    for gone in used["removed_extensions"]:
                        ui.warn(f"{item.name}: removed {gone}, which no profile covers")
            tool = install_ipa(device, to_install, item.bundle_id, ui, store=False, expect_version=item.available)
            if tool:
                if not device.runner.dry_run:
                    ui.ok(f"{item.name} {item.available or ''} installed ({tool})")
                    if to_install != item.ipa:
                        to_install.unlink(missing_ok=True)
                report["installed"].append(item.name)
                if item.source_url:
                    report["origins"].append({"bundleIdentifier": item.bundle_id, "name": item.source_name or item.name,
                                              "sourceURL": item.source_url, "version": item.available or ""})
            else:
                report["failed"].append(item.name)
        except SetupError as exc:
            ui.fail(str(exc))
            report["failed"].append(item.name)

    # Apps from a source that were already present still belong to Eider's
    # hand-over, so its Updates tab follows them too.
    report["origins"] += present_origins(plan)

    # ── App Store apps ──
    if store_items:
        _run_store(manifest, device, ui, store_items, report, assume_yes, env)

    for item in plan.by_action("pending"):
        line = f"{item.name}: {item.reason}" if item.reason else item.name
        if item.store:
            line += f" ({store_link(dict(item.app, bundle_id=item.bundle_id))})"
        report["pending"].append(line)
    if report["pending"]:
        others = [i.name for i in plan.by_action("pending") if i.name not in report["not_found"]]
        shown = ", ".join(others[:6]) + (f" and {len(others) - 6} more" if len(others) > 6 else "")
        ui.todo(f"{len(report['pending'])} app(s) are yours to install:",
                f"install {len(others)} app(s) by hand: {shown}" if others else "")
        for line in report["pending"]:
            ui.info(f"- {line}")
    return report


def _run_store(manifest: Manifest, device: Device, ui: Ui, items: List[Item], report: Dict[str, Any],
               assume_yes: bool, env: Optional[Dict[str, str]]) -> None:
    store = AppStore(device, manifest, ui, env)
    if not store.exe:
        ui.fail("appstore.method is ipatool, but ipatool is not installed")
        report["failed"] += [i.name for i in items]
        return
    if device.runner.dry_run:
        for item in items:
            ui.would(f"download {item.name} from the App Store and install it")
        report["installed"] += [i.name for i in items]
        return
    if not store.signed_in():
        ui.todo("sign ipatool in once, in a terminal, then run this again: ipatool auth login --email <your Apple Account>")
        report["pending"] += [f"{i.name}: waiting for the App Store sign-in" for i in items]
        return
    marker = state_dir(env) / device.udid / "appstore-proven"
    proven = marker.is_file()

    def one(item: Item) -> bool:
        try:
            ipa = store.fetch(item)
        except SetupError as exc:
            ui.fail(str(exc))
            report["failed"].append(item.name)
            return False
        tool = install_ipa(device, ipa, item.bundle_id, ui, store=True)
        ipa.unlink(missing_ok=True)
        if tool:
            ui.ok(f"{item.name} installed from the App Store ({tool})")
            report["installed"].append(item.name)
            return True
        report["failed"].append(item.name)
        return False

    remaining = list(items)
    if manifest["appstore"].get("canary", True) and not proven:
        # One app first. Whether an App Store IPA opens without asking for the
        # account's password depends on the device being signed in to the same
        # account, and nothing but opening the app shows it.
        first = remaining.pop(0)
        if not one(first):
            report["pending"] += [f"{i.name}: stopped after the first App Store install failed" for i in remaining]
            return
        if not assume_yes and not ui.ask(
                f"Open {first.name} on the device. Did it open without asking for your Apple Account password?",
                default=False):
            ui.todo("App Store installs stopped. Sign the device in to the same Apple Account in the App Store, "
                    "open the app once, and run this again")
            report["pending"] += [f"{i.name}: waiting for the App Store check" for i in remaining]
            return
        marker.parent.mkdir(parents=True, exist_ok=True)
        marker.write_text("ok\n")

    workers = max(1, int(manifest["appstore"].get("parallel", 3)))
    with concurrent.futures.ThreadPoolExecutor(max_workers=workers) as pool:
        futures = {pool.submit(store.fetch, item): item for item in remaining}
        for future in concurrent.futures.as_completed(futures):
            item = futures[future]
            try:
                ipa = future.result()
            except SetupError as exc:
                ui.fail(str(exc))
                report["failed"].append(item.name)
                continue
            tool = install_ipa(device, ipa, item.bundle_id, ui, store=True)
            ipa.unlink(missing_ok=True)
            if tool:
                ui.ok(f"{item.name} installed from the App Store ({tool})")
                report["installed"].append(item.name)
            else:
                report["failed"].append(item.name)


# ── Capture ─────────────────────────────────────────────────────────────────
def capture(device: Device, ui: Ui, country: str = "us", env: Optional[Dict[str, str]] = None) -> Dict[str, Any]:
    """The device's own apps as manifest entries, sorted into App Store apps
    and custom ones by who signed them."""
    store = Store(country, env)
    entries: Dict[str, Any] = {}
    counts = {"appstore": 0, "custom": 0, "testflight": 0}
    for bundle, app in sorted(device.user_apps().items()):
        name = str(app.get("CFBundleDisplayName") or app.get("CFBundleName") or bundle).strip("\u200e ").strip()
        key = name
        suffix = 2
        while key in entries:
            key = f"{name} ({suffix})"
            suffix += 1
        signer = app.get("SignerIdentity", "")
        if signer == APP_STORE_SIGNER:
            entry: Dict[str, Any] = {"source": "appstore", "bundle_id": bundle}
            found = store.lookup(bundle_id=bundle)
            if found and found.get("id"):
                entry["id"] = found["id"]
            counts["appstore"] += 1
        elif signer == TESTFLIGHT_SIGNER:
            entry = {"source": "manual", "bundle_id": bundle, "note": "a TestFlight build: install it from TestFlight"}
            counts["testflight"] += 1
        else:
            entry = {"source": "custom", "bundle_id": bundle}
            counts["custom"] += 1
        entries[key] = entry
    store.save()
    ui.info(f"{counts['appstore']} App Store app(s), {counts['custom']} custom, {counts['testflight']} from TestFlight")
    return entries
