"""Sign an IPA for one device with the owner's developer certificate.

The identity is whatever the login keychain holds; on a fleet Mac that is the
.p12 `signing-import` took from the certificates folder in iCloud Drive, with
its password from secrets.env.age. This module never sees a password and
never reads a .p12: it asks `security` which identities exist and `codesign`
to use one. The provisioning profiles are read from the same folder.

An IPA whose own embedded profile already provisions this device (an Xcode
build of the owner's) is installed as it is; anything else is re-signed:
profile replaced, entitlements taken from the profile, nested code signed
inside out. A profile is chosen only when it names this device, covers the
app's identifier, has not expired, and was issued for an identity this Mac
holds. No match is an error that says which of those failed, never a guess.
"""
from __future__ import annotations

import datetime
import hashlib
import os
import plistlib
import re
import shutil
import tempfile
from pathlib import Path
from typing import Any, Dict, List, Optional, Tuple

from .util import Runner, SetupError, Tools, ensure_local

MACHO_MAGIC = {b"\xfe\xed\xfa\xce", b"\xfe\xed\xfa\xcf", b"\xce\xfa\xed\xfe", b"\xcf\xfa\xed\xfe",
               b"\xca\xfe\xba\xbe", b"\xbe\xba\xfe\xca"}


class Profile:
    def __init__(self, path: Path, data: Dict[str, Any]):
        self.path = path
        self.data = data
        self.name = data.get("Name", path.name)
        self.uuid = data.get("UUID", "")
        self.entitlements: Dict[str, Any] = data.get("Entitlements") or {}
        self.app_id: str = str(self.entitlements.get("application-identifier", ""))
        teams = data.get("TeamIdentifier") or []
        self.team: str = teams[0] if teams else self.app_id.split(".", 1)[0]
        self.devices = [str(d).lower() for d in data.get("ProvisionedDevices") or []]
        self.all_devices = bool(data.get("ProvisionsAllDevices"))
        self.expires = data.get("ExpirationDate")
        self.cert_sha1 = [hashlib.sha1(c).hexdigest().upper() for c in data.get("DeveloperCertificates") or []]

    def expired(self, now: Optional[datetime.datetime] = None) -> bool:
        if not isinstance(self.expires, datetime.datetime):
            return False
        now = now or datetime.datetime.utcnow()
        return self.expires.replace(tzinfo=None) <= now

    def covers_device(self, udid: str) -> bool:
        return self.all_devices or udid.lower() in self.devices

    def covers_bundle(self, bundle_id: str) -> int:
        """0 no, 1 through a wildcard, 2 exactly."""
        pattern = self.app_id.split(".", 1)[1] if "." in self.app_id else ""
        if pattern == bundle_id:
            return 2
        if pattern == "*":
            return 1
        if pattern.endswith(".*") and bundle_id.startswith(pattern[:-1]):
            return 1
        return 0


def decode_profile(path: Path, runner: Runner, tools: Tools) -> Profile:
    """A .mobileprovision is a CMS envelope around a plist; `security cms`
    opens it without trusting anything inside."""
    security = tools.need("security", "it reads provisioning profiles")
    ensure_local(path)
    result = runner.read([security, "cms", "-D", "-i", str(path)], timeout=30)
    start = result.out.find("<?xml")
    if not result.ok or start < 0:
        raise SetupError(f"{path.name} is not a readable provisioning profile")
    try:
        return Profile(path, plistlib.loads(result.out[start:].encode("utf-8")))
    except Exception as exc:
        raise SetupError(f"{path.name} is not a readable provisioning profile ({exc})") from exc


def keychain_identities(runner: Runner, tools: Tools) -> Dict[str, str]:
    """SHA-1 -> name of every valid code-signing identity in the keychain."""
    security = tools.need("security", "it lists signing identities")
    result = runner.read([security, "find-identity", "-v", "-p", "codesigning"], timeout=30)
    found: Dict[str, str] = {}
    for line in result.out.splitlines():
        match = re.match(r'\s*\d+\)\s+([0-9A-F]{40})\s+"(.*)"', line)
        if match:
            found[match.group(1)] = match.group(2)
    return found


def certificates_dir(manifest, env=None) -> Optional[Path]:
    """The folder holding the .p12 and .mobileprovision files: the manifest's
    `signing.certificates_dir`, else what this Mac declares in paths.env (on
    fleet, the folder signing-import reads). None when neither names one."""
    from .util import expand, read_paths_env, variables
    env = env if env is not None else dict(os.environ)
    declared = manifest["signing"].get("certificates_dir")
    if declared:
        return expand(declared, variables(manifest.folder, env), manifest.folder)
    fallback = env.get("IOS_SETUP_CERTIFICATES_DIR") or read_paths_env(env.get("SC_PATHS_ENV")).get("SC_SIGNING_CERTIFICATES_DIR")
    return Path(os.path.expanduser(fallback)) if fallback else None


class Signer:
    def __init__(self, runner: Runner, tools: Tools, certificates_dir: Optional[Path],
                 identity: Optional[str] = None, profile: Optional[Path] = None,
                 extensions: str = "keep-covered"):
        self.runner, self.tools = runner, tools
        self.certificates_dir = certificates_dir
        self.identity_hint = identity
        self.profile_hint = profile
        self.extensions = extensions
        self._profiles: Optional[List[Profile]] = None
        self._identities: Optional[Dict[str, str]] = None

    def profiles(self) -> List[Profile]:
        if self._profiles is None:
            paths: List[Path] = []
            if self.profile_hint:
                paths.append(self.profile_hint)
            elif self.certificates_dir and self.certificates_dir.is_dir():
                paths = sorted(self.certificates_dir.glob("*.mobileprovision"))
            self._profiles = []
            for path in paths:
                try:
                    self._profiles.append(decode_profile(path, self.runner, self.tools))
                except SetupError:
                    continue
        return self._profiles

    def identities(self, refresh: bool = False) -> Dict[str, str]:
        if self._identities is None or refresh:
            self._identities = keychain_identities(self.runner, self.tools)
        return self._identities

    def import_from_folder(self) -> bool:
        """Ask fleet's signing-import to load the folder's .p12 into the
        keychain. It owns the password handling; absent (a Mac without
        fleet), the person imports the certificate themselves."""
        exe = self.tools.find("signing-import")
        if not exe:
            return False
        env = {"SC_SIGNING_CERTIFICATES_DIR": str(self.certificates_dir)} if self.certificates_dir else None
        result = self.runner.act("import the signing certificate from the certificates folder", [exe],
                                 timeout=300, env=env)
        self._identities = None
        return bool(result and result.ok)

    def choose(self, bundle_id: str, udid: str) -> Tuple[Profile, str]:
        """The profile and the identity (SHA-1) to sign `bundle_id` with for
        the device `udid`, or an error naming what is missing."""
        profiles = self.profiles()
        if not profiles:
            where = self.profile_hint or self.certificates_dir or "no certificates folder is declared"
            raise SetupError(f"no provisioning profile found ({where}); put the .mobileprovision that goes with "
                             "your certificate there, or set signing.certificates_dir in the manifest")
        identities = self.identities()
        reasons: List[str] = []
        ranked: List[Tuple[int, datetime.datetime, Profile, str]] = []
        for profile in profiles:
            if profile.expired():
                reasons.append(f"{profile.name}: expired")
                continue
            if not profile.covers_device(udid):
                reasons.append(f"{profile.name}: this device is not in it")
                continue
            rank = profile.covers_bundle(bundle_id)
            if not rank:
                reasons.append(f"{profile.name}: it is for {profile.app_id}, not {bundle_id}")
                continue
            held = [s for s in profile.cert_sha1 if s in identities]
            if self.identity_hint:
                held = [s for s in held if s == self.identity_hint.upper() or identities[s] == self.identity_hint]
            if not held:
                reasons.append(f"{profile.name}: its certificate is not in the keychain")
                continue
            when = profile.expires if isinstance(profile.expires, datetime.datetime) else datetime.datetime.max
            ranked.append((rank, when.replace(tzinfo=None), profile, held[0]))
        if not ranked:
            raise SetupError(f"no profile can sign {bundle_id} for this device: " + "; ".join(reasons))
        ranked.sort(key=lambda r: (r[0], r[1]), reverse=True)
        return ranked[0][2], ranked[0][3]

    # ── The IPA ─────────────────────────────────────────────────────────────
    def unpack(self, ipa: Path, into: Path) -> Path:
        """Unpack with ditto, which keeps the symlinks and permission bits a
        framework needs (Python's zipfile keeps neither)."""
        ditto = self.tools.need("ditto", "it unpacks the IPA")
        result = self.runner.read([ditto, "-x", "-k", str(ipa), str(into)], timeout=900)
        apps = sorted((into / "Payload").glob("*.app")) if (into / "Payload").is_dir() else []
        if not result.ok or len(apps) != 1:
            raise SetupError(f"{ipa.name} is not an IPA with one app in Payload/ ({result.tail() or 'unexpected contents'})")
        return apps[0]

    def embedded_profile(self, app: Path) -> Optional[Profile]:
        path = app / "embedded.mobileprovision"
        if not path.is_file():
            return None
        try:
            return decode_profile(path, self.runner, self.tools)
        except SetupError:
            return None

    def ready_for(self, ipa: Path, udid: str) -> bool:
        """True when the IPA is already signed for this device, so re-signing
        it would only throw away the entitlements its own build chose."""
        with tempfile.TemporaryDirectory(prefix="ios-setup-peek.") as tmp:
            try:
                app = self.unpack(ipa, Path(tmp))
            except SetupError:
                return False
            profile = self.embedded_profile(app)
            return bool(profile and not profile.expired() and profile.covers_device(udid))

    def entitlements_for(self, profile: Profile, bundle_id: str) -> Dict[str, Any]:
        """The profile's entitlements, with its wildcards made concrete: iOS
        refuses a signature whose application-identifier is `TEAM.*`."""
        ent = dict(profile.entitlements)
        ent["application-identifier"] = f"{profile.team}.{bundle_id}"
        groups = ent.get("keychain-access-groups")
        if isinstance(groups, list):
            ent["keychain-access-groups"] = [f"{profile.team}.{bundle_id}" if g.endswith(".*") else g for g in groups]
        return ent

    def _bundle_id(self, bundle: Path) -> str:
        try:
            with open(bundle / "Info.plist", "rb") as handle:
                return str(plistlib.load(handle).get("CFBundleIdentifier", ""))
        except Exception:
            return ""

    def _codesign(self, target: Path, identity: str, entitlements: Optional[Path] = None) -> None:
        codesign = self.tools.need("codesign", "it signs the app")
        argv = [codesign, "--force", "--sign", identity, "--timestamp=none", "--generate-entitlement-der"]
        if entitlements:
            argv += ["--entitlements", str(entitlements)]
        argv.append(str(target))
        result = self.runner.read(argv, timeout=300)
        if not result.ok:
            raise SetupError(f"codesign failed on {target.name}: {result.tail()}")

    def _loose_code(self, bundle: Path) -> List[Path]:
        """Mach-O files directly inside a bundle that are not its main
        executable (dylibs dropped beside it), which codesign does not reach
        from the bundle's own signature."""
        found = []
        for path in sorted(bundle.iterdir()):
            if path.is_file() and not path.is_symlink() and path.suffix in (".dylib", ""):
                try:
                    with open(path, "rb") as handle:
                        if handle.read(4) in MACHO_MAGIC and path.suffix == ".dylib":
                            found.append(path)
                except OSError:
                    continue
        return found

    def sign(self, ipa: Path, udid: str, out: Path) -> Dict[str, Any]:
        """Re-sign `ipa` for `udid` into `out`. Returns what was used."""
        work = Path(tempfile.mkdtemp(prefix="ios-setup-sign."))
        try:
            app = self.unpack(ipa, work)
            bundle_id = self._bundle_id(app)
            if not bundle_id:
                raise SetupError(f"{ipa.name}: the app has no CFBundleIdentifier")
            profile, identity = self.choose(bundle_id, udid)
            removed: List[str] = []
            # Nested bundles first: a signature seals what is inside it.
            nested: List[Tuple[Path, Optional[Profile]]] = []
            for folder in ("PlugIns", "Extensions", "Watch"):
                root = app / folder
                if not root.is_dir():
                    continue
                for child in sorted(root.iterdir()):
                    if child.suffix not in (".appex", ".app"):
                        continue
                    child_id = self._bundle_id(child)
                    try:
                        child_profile, _ = self.choose(child_id, udid) if self.extensions != "remove" else (None, "")
                    except SetupError:
                        child_profile = None
                    if child_profile is None:
                        # An extension no profile covers cannot run, and iOS
                        # refuses the whole install over it.
                        shutil.rmtree(child)
                        removed.append(child.name)
                    else:
                        nested.append((child, child_profile))
            for child, child_profile in nested:
                self._sign_bundle(child, child_profile, identity, work)
            self._sign_bundle(app, profile, identity, work)
            verify = self.runner.read([self.tools.need("codesign", "it checks the signature"),
                                       "--verify", "--deep", "--strict", str(app)], timeout=300)
            if not verify.ok:
                raise SetupError(f"the signed app does not verify: {verify.tail()}")
            out.parent.mkdir(parents=True, exist_ok=True)
            partial = out.with_name(out.name + ".part")
            if partial.exists():
                partial.unlink()
            zipper = self.tools.need("zip", "it packs the signed IPA")
            packed = self.runner.read([zipper, "-qry", str(partial), "Payload"], timeout=900, cwd=str(work))
            if not packed.ok:
                raise SetupError(f"could not pack the signed IPA: {packed.tail()}")
            os.replace(partial, out)
            return {"bundle_id": bundle_id, "profile": profile.name, "team": profile.team,
                    "identity": self.identities().get(identity, identity), "removed_extensions": removed}
        finally:
            shutil.rmtree(work, ignore_errors=True)

    def _sign_bundle(self, bundle: Path, profile: Profile, identity: str, work: Path) -> None:
        bundle_id = self._bundle_id(bundle)
        shutil.copyfile(profile.path, bundle / "embedded.mobileprovision")
        frameworks = bundle / "Frameworks"
        if frameworks.is_dir():
            for item in sorted(frameworks.iterdir()):
                if item.suffix in (".framework", ".dylib"):
                    self._codesign(item, identity)
        for loose in self._loose_code(bundle):
            self._codesign(loose, identity)
        ent_path = work / (re.sub(r"[^A-Za-z0-9.-]", "_", bundle_id or bundle.name) + ".entitlements.plist")
        with open(ent_path, "wb") as handle:
            plistlib.dump(self.entitlements_for(profile, bundle_id), handle)
        self._codesign(bundle, identity, ent_path)
