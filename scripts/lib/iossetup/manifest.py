"""The manifest: what a device should have, as layered JSON.

Layers, later over earlier, the way app-sources.json is layered:
  1. the base that ships with fleet (ios-setup.json beside scripts/),
  2. the owner's own `manifest.json` in the setup folder,
  3. the `devices.<label>` block that matches the connected device.
A dict merges key by key, `null` removes a key, anything else replaces. Keys
that start with `_` are comments and are dropped.

The owner's manifest is read from disk at every run and never copied into the
Nix store: it names what a person owns, so it must stay out of a public
repository, and editing it must not need a rebuild.
"""
from __future__ import annotations

import copy
import os
import re
from pathlib import Path
from typing import Any, Dict, List, Optional

from .util import SetupError, read_json, read_paths_env

FORMAT_VERSION = 1
SOURCES = ("appstore", "ipa", "url", "source", "custom", "manual")
DEVICE_CLASSES = ("iphone", "ipad")
APP_STORE_URL = re.compile(r"^https://apps\.apple\.com/(?:[a-z]{2}/)?app/(?:[^/]+/)?id(\d+)", re.I)
BUNDLE_ID = re.compile(r"^[A-Za-z0-9][A-Za-z0-9.-]*\.[A-Za-z0-9.-]+$")

# What a manifest may say at its top level, and in a device block. A key
# outside this list is refused by name: a typo in `apps` that silently means
# "no apps" is the failure this tool exists to prevent.
TOP_KEYS = {
    "version", "apps", "appstore", "sources", "ipa_dirs", "signing", "eider", "layout",
    "layout_options", "profiles", "backup", "settings", "mail", "devices",
}
DEVICE_KEYS = TOP_KEYS - {"version", "devices"} | {"match"}

DEFAULTS: Dict[str, Any] = {
    "version": FORMAT_VERSION,
    "apps": {},
    "appstore": {"method": "none", "country": "us", "canary": True, "parallel": 3},
    "sources": [],
    "ipa_dirs": [],
    "signing": {"certificates_dir": None, "identity": None, "profile": None, "extensions": "keep-covered"},
    "eider": {"bundle_id": "io.github.ayush5harma.EideriOS", "handover": False, "pairing_file": None,
              "certificate": {}},
    "layout": {},
    "layout_options": {"create_widgets": False},
    "profiles": [],
    "backup": {"dir": None, "keep": 1, "keep_local": False, "part_size_mb": 2048, "system": True, "settings": True},
    "settings": {
        "builtin_checklist": True,
        "checklists": [],
        "skip": [],
        "extra": [],
        "notifications": {"enabled": False, "default": "keep", "dock_folders": None, "turn_on": False, "profiles": {},
                          "categories": {}, "apps": {}},
        "automation": {"wda_bundle_id": None, "labels": {}},
    },
    "mail": {"enabled": False, "accounts": True, "mirror": True, "skip": [], "settings": {}, "choices": {}},
    "devices": {},
}


def merge(base: Any, over: Any) -> Any:
    """Deep-merge `over` onto `base`. null removes; a non-dict replaces."""
    if not isinstance(base, dict) or not isinstance(over, dict):
        return copy.deepcopy(over)
    out = {k: copy.deepcopy(v) for k, v in base.items()}
    for key, value in over.items():
        if key.startswith("_"):
            continue
        if value is None:
            out.pop(key, None)
        elif isinstance(value, dict) and isinstance(out.get(key), dict):
            out[key] = merge(out[key], value)
        else:
            out[key] = copy.deepcopy(value)
    return out


def strip_comments(value: Any) -> Any:
    if isinstance(value, dict):
        return {k: strip_comments(v) for k, v in value.items() if not k.startswith("_")}
    if isinstance(value, list):
        return [strip_comments(v) for v in value]
    return value


def setup_dir(explicit: Optional[str] = None, env: Optional[Dict[str, str]] = None) -> Path:
    """Where the owner's manifest lives: --dir, IOS_SETUP_DIR, what fleet
    declares for this Mac (SC_IOS_SETUP_DIR, from `sc.iosSetup.dir`), else
    ~/.config/ios-setup."""
    env = env if env is not None else dict(os.environ)
    for candidate in (explicit, env.get("IOS_SETUP_DIR"), read_paths_env(env.get("SC_PATHS_ENV")).get("SC_IOS_SETUP_DIR")):
        if candidate:
            return Path(os.path.expanduser(candidate))
    return Path(env.get("HOME") or str(Path.home())) / ".config" / "ios-setup"


def base_manifest_path(env: Optional[Dict[str, str]] = None) -> Path:
    env = env if env is not None else dict(os.environ)
    if env.get("IOS_SETUP_BASE"):
        return Path(env["IOS_SETUP_BASE"])
    # scripts/lib/iossetup/manifest.py -> the repository root.
    return Path(__file__).resolve().parents[3] / "ios-setup.json"


def normalise_app(name: str, entry: Any) -> Dict[str, Any]:
    """One app entry as a dict. A string is shorthand: an App Store link, an
    .ipa path or address, or a bare bundle identifier."""
    if isinstance(entry, str):
        text = entry.strip()
        match = APP_STORE_URL.match(text)
        if match:
            entry = {"source": "appstore", "id": int(match.group(1))}
        elif text.lower().startswith("https://") and text.lower().split("?")[0].endswith(".ipa"):
            entry = {"source": "url", "url": text}
        elif text.lower().endswith(".ipa"):
            entry = {"source": "ipa", "path": text}
        elif BUNDLE_ID.match(text):
            entry = {"source": "custom", "bundle_id": text}
        else:
            raise SetupError(
                f"apps.{name}: `{text}` is not an App Store link (https://apps.apple.com/.../id123), "
                "an .ipa path or address, or a bundle identifier")
    if not isinstance(entry, dict):
        raise SetupError(f"apps.{name}: expected an object or a string, found {type(entry).__name__}")
    app = strip_comments(entry)
    source = app.get("source")
    if source is None:
        if "path" in app:
            source = "ipa"
        elif "url" in app:
            source = "url"
        elif "id" in app:
            source = "appstore"
        else:
            source = "custom"
        app["source"] = source
    if source not in SOURCES:
        raise SetupError(f"apps.{name}: source `{source}` is not one of {', '.join(SOURCES)}")
    known = {"source", "bundle_id", "id", "path", "url", "sha256", "devices", "sign", "notify", "note", "name",
             "listed_as", "source_url"}
    unknown = sorted(set(app) - known)
    if unknown:
        raise SetupError(f"apps.{name}: unknown field(s) {', '.join(unknown)}")
    if source == "appstore" and not (app.get("id") or app.get("bundle_id")):
        raise SetupError(f"apps.{name}: an App Store app needs `id` or `bundle_id`")
    if source == "ipa" and not app.get("path"):
        raise SetupError(f"apps.{name}: source `ipa` needs `path`")
    if source == "url":
        url = str(app.get("url") or "")
        if not url.lower().startswith("https://"):
            raise SetupError(f"apps.{name}: source `url` needs an https address")
    if source in ("source", "custom") and not app.get("bundle_id"):
        raise SetupError(f"apps.{name}: source `{source}` needs `bundle_id`")
    for key in ("listed_as", "source_url"):
        if key in app and (source not in ("source", "custom") or not isinstance(app[key], str) or not app[key].strip()):
            raise SetupError(f"apps.{name}: `{key}` is text, for an app that comes from `sources`")
    if "id" in app and not isinstance(app["id"], int):
        raise SetupError(f"apps.{name}: `id` is the App Store's number, not text")
    if "sha256" in app and not re.fullmatch(r"[0-9a-fA-F]{64}", str(app["sha256"])):
        raise SetupError(f"apps.{name}: `sha256` must be 64 hexadecimal characters")
    devices = app.get("devices")
    if devices is not None and (not isinstance(devices, list) or not all(isinstance(d, str) for d in devices)):
        raise SetupError(f"apps.{name}: `devices` is a list of device classes or labels")
    app.setdefault("name", name)
    return app


def _check_keys(where: str, value: Dict[str, Any], allowed) -> None:
    unknown = sorted(k for k in value if not k.startswith("_") and k not in allowed)
    if unknown:
        raise SetupError(f"{where}: unknown key(s) {', '.join(unknown)}; it takes {', '.join(sorted(allowed))}")


KINDS = (("apps", dict), ("appstore", dict), ("sources", list), ("ipa_dirs", list), ("signing", dict),
         ("eider", dict), ("layout", dict), ("profiles", list), ("backup", dict), ("settings", dict),
         ("devices", dict), ("layout_options", dict), ("mail", dict))


def _check_kind(where: str, key: str, value: Any, kind: type) -> None:
    if not isinstance(value, kind):
        raise SetupError(f"{where}: `{key}` must be {'an object' if kind is dict else 'a list'}")


def validate(manifest: Dict[str, Any], where: str = "manifest") -> None:
    _check_keys(where, manifest, TOP_KEYS)
    version = manifest.get("version", FORMAT_VERSION)
    if version != FORMAT_VERSION:
        raise SetupError(f"{where}: version {version} is not supported (this ios-setup reads version {FORMAT_VERSION})")
    for key, kind in KINDS:
        if key in manifest:
            _check_kind(where, key, manifest[key], kind)
    method = manifest.get("appstore", {}).get("method", "none")
    if method not in ("none", "ipatool"):
        raise SetupError(f"{where}: appstore.method is `none` or `ipatool`, not `{method}`")
    for url in manifest.get("sources", []):
        if not isinstance(url, str) or not url.lower().startswith("https://"):
            raise SetupError(f"{where}: sources takes https addresses, not `{url}`")
    for label, block in manifest.get("devices", {}).items():
        if label.startswith("_"):
            continue
        if not isinstance(block, dict):
            raise SetupError(f"{where}: devices.{label} must be an object")
        _check_keys(f"{where}: devices.{label}", block, DEVICE_KEYS)
        # A block is merged over the top level, so a wrong type there breaks
        # the run just the same. null stays allowed: it removes the key.
        for key, kind in KINDS:
            if block.get(key) is not None:
                _check_kind(f"{where}: devices.{label}", key, block[key], kind)
        match = block.get("match")
        if not isinstance(match, dict) or not (set(match) & {"udid", "name", "class"}):
            raise SetupError(f"{where}: devices.{label}.match needs `udid`, `name` or `class`")


class Manifest:
    """The merged manifest for one device, with paths still unexpanded."""

    def __init__(self, data: Dict[str, Any], folder: Path, label: Optional[str] = None,
                 layers: Optional[List[str]] = None):
        self.data = data
        self.folder = folder
        self.label = label
        self.layers = layers or []
        self.apps: Dict[str, Dict[str, Any]] = {}
        for name, entry in data.get("apps", {}).items():
            self.apps[name] = normalise_app(name, entry)

    def __getitem__(self, key: str) -> Any:
        return self.data[key]

    def get(self, key: str, default: Any = None) -> Any:
        return self.data.get(key, default)

    def apps_for(self, device_class: str) -> Dict[str, Dict[str, Any]]:
        """The apps meant for this device: an entry with no `devices` is for
        every device; otherwise the class or this device's label must be named."""
        wanted = {}
        for name, app in self.apps.items():
            devices = app.get("devices")
            if devices is None or device_class in devices or (self.label and self.label in devices):
                wanted[name] = app
        return wanted


def match_device(devices: Dict[str, Any], udid: str, name: str, device_class: str) -> Optional[str]:
    """The label of the device block for this device. A udid match beats a
    name match beats a class match; two blocks at the same rank is an error,
    because guessing between them would configure the wrong phone."""
    ranked: Dict[int, List[str]] = {0: [], 1: [], 2: []}
    for label, block in devices.items():
        if label.startswith("_") or not isinstance(block, dict):
            continue
        match = block.get("match") or {}
        if match.get("udid") and str(match["udid"]).lower() == udid.lower():
            ranked[0].append(label)
        elif match.get("name") and match["name"] == name and not match.get("udid"):
            ranked[1].append(label)
        elif match.get("class") and str(match["class"]).lower() == device_class and not (match.get("udid") or match.get("name")):
            ranked[2].append(label)
    for rank in (0, 1, 2):
        if len(ranked[rank]) > 1:
            raise SetupError("more than one devices block matches this device: " + ", ".join(sorted(ranked[rank])))
        if ranked[rank]:
            return ranked[rank][0]
    return None


def load(folder: Path, device: Optional[Dict[str, str]] = None, env: Optional[Dict[str, str]] = None,
         require_owner: bool = False) -> Manifest:
    """Read and merge the layers. `device` is {udid, name, class}; without it
    no device block is applied (status of the manifest alone)."""
    layers: List[str] = []
    data = copy.deepcopy(DEFAULTS)
    base = base_manifest_path(env)
    if base.is_file():
        shipped = strip_comments(read_json(base))
        validate(shipped, str(base))
        data = merge(data, shipped)
        layers.append(str(base))
    owner = folder / "manifest.json"
    if owner.is_file():
        own = strip_comments(read_json(owner))
        validate(own, str(owner))
        data = merge(data, own)
        layers.append(str(owner))
    elif require_owner:
        raise SetupError(
            f"no manifest at {owner}. Connect the device you want to copy and run `ios-setup capture`, "
            "or write one by hand (docs/ios-setup.md has the format)")
    label = None
    if device is not None:
        label = match_device(data.get("devices", {}), device["udid"], device["name"], device["class"])
        if label:
            block = {k: v for k, v in data["devices"][label].items() if k != "match"}
            data = merge(data, block)
            layers.append(f"devices.{label}")
    return Manifest(data, folder, label, layers)
