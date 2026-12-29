#!/usr/bin/env bash
#
# Apps: picking versions, checking downloads, reading an IPA, planning with the
# App Store off, and installing through whichever tool really does it.
#
#   bash test/ios-setup/apps.sh
set -u
# shellcheck source-path=SCRIPTDIR source=fixtures/world.sh
. "$(dirname "${BASH_SOURCE[0]}")/fixtures/world.sh"

python3 - <<'EOF'
import hashlib, json, os
from harness import *
from iossetup import apps
from iossetup.util import version_key

# ── Versions and sources ────────────────────────────────────────────────────
order = ["1.9", "1.10", "2.0b1", "2.0b2", "2.0rc1", "2.0", "2.0.1", "2.1"]
equal("versions sort the way people read them", sorted(reversed(order), key=version_key), order)
check("2.0, 2 and 2.0.0 are one version", version_key("2.0") == version_key("2") == version_key("2.0.0"))
check("any version is newer than none", version_key("0.1") > version_key(""))

def listed(*versions):
    return [{"version": v, "downloadURL": f"https://example.com/{v}.ipa", "sha256": "AB" * 32} for v in versions]
source = {"apps": [
    {"bundleIdentifier": "com.example.many", "name": "Many", "versions": listed("1.9", "1.10", "1.2")},
    {"bundleIdentifier": "com.example.beta", "versions": listed("2.0b1", "2.0")},
    {"bundleIdentifier": "com.example.old", "version": "3", "downloadURL": "https://example.com/3.ipa"},
    {"bundleIdentifier": "com.example.empty", "versions": []},
    {"name": "no identifier"},
]}
found = apps.parse_source(source, "https://example.com/source.json")
equal("the newest listed version is picked", (found["com.example.many"][0]["version"], found["com.example.many"][0]["url"]),
      ("1.10", "https://example.com/1.10.ipa"))
equal("a release beats its own beta", found["com.example.beta"][0]["version"], "2.0")
equal("the digest is compared in lower case", found["com.example.many"][0]["sha256"], "ab" * 32)
equal("the old one-version form is read", found["com.example.old"][0]["version"], "3")
equal("entries with nothing to fetch are dropped", sorted(found), ["com.example.beta", "com.example.many", "com.example.old"])
# A source that lists every release on its own, newest first, and several
# builds of one app under one id.
def entry(name, version, bundle="com.example.tube"):
    return {"bundleIdentifier": bundle, "name": name, "version": version, "downloadURL": f"https://example.com/{name}-{version}.ipa"}
tube = apps.parse_source({"apps": [entry("Tube (Plus 1.1.6)", "21.51"), entry("Tube (Plus 1.1.5)", "21.51"),
                                   entry("Tube (iOS 15)", "21.50"), entry("Tube (iOS 16)", "21.50"), entry("Tube (iOS 16)", "21.40"),
                                   entry("Tube++", "13.02")]}, "https://example.com/a.json")["com.example.tube"]
picked = lambda **app: (lambda e: e and (e["name"], e["version"]))(apps.choose_listed(tube, app))
equal("the newest entry is taken, not the last; the first on a tie", picked(), ("Tube (Plus 1.1.6)", "21.51"))
equal("`listed_as` holds to one build, whatever version its name carries", picked(listed_as="Tube (Plus 1.0.2)"), ("Tube (Plus 1.1.6)", "21.51"))
equal("a whole number in the name tells builds apart", picked(listed_as="tube (ios 16)"), ("Tube (iOS 16)", "21.50"))
equal("a build no source lists is not replaced by another", picked(listed_as="Tube Lite"), None)
equal("`source_url` holds to one source", picked(source_url="https://example.com/b.json"), None)
refuses("a document that is not a source", lambda: apps.parse_source({}, "https://example.com/x"), "no `apps` list")

# ── Downloading ─────────────────────────────────────────────────────────────
payload = W / "payload.ipa"
payload.write_bytes(b"not really an ipa")
good = hashlib.sha256(payload.read_bytes()).hexdigest()
dest = W / "downloads" / "got.ipa"
refuses("file:// is refused unless the suite asks for it", lambda: apps.download(payload.as_uri(), dest), "only https")
refuses("http is refused", lambda: apps.download("http://example.com/a.ipa", dest), "only https")
os.environ["IOS_SETUP_ALLOW_FILE_URLS"] = "1"
refuses("a wrong SHA-256 is refused", lambda: apps.download(payload.as_uri(), dest, "0" * 64), "SHA-256")
equal("and leaves no file, whole or partial", list(dest.parent.iterdir()), [])
equal("the right one is fetched", apps.download(payload.as_uri(), dest, good.upper()), dest)
equal("and is the same bytes", dest.read_bytes(), payload.read_bytes())
dest.write_bytes(b"damaged")
apps.download(payload.as_uri(), dest, good)
equal("a cached file that no longer matches is fetched again", dest.read_bytes(), payload.read_bytes())
refuses("a missing file is a message", lambda: apps.download((W / "absent").as_uri(), W / "downloads" / "no.ipa"), "download failed")
os.environ.pop("IOS_SETUP_ALLOW_FILE_URLS")

# ── Reading an IPA ──────────────────────────────────────────────────────────
mine = ipa(W / "setup" / "ipas" / "mine.ipa", "com.example.mine", "1.4", "Mine")
equal("bundle id, version and name come from the IPA", apps.ipa_info(mine),
      {"bundle_id": "com.example.mine", "version": "1.4", "name": "Mine"})
refuses("something that is not a zip", lambda: apps.ipa_info(payload), "not a readable IPA")
ipa(W / "setup" / "ipas" / "nested" / "mine-old.ipa", "com.example.mine", "1.3")
(W / "setup" / "ipas" / "junk.ipa").write_bytes(b"junk")
equal("the newest .ipa per app is found, junk ignored",
      {k: v["version"] for k, v in apps.scan_ipa_dirs([W / "setup" / "ipas"]).items()}, {"com.example.mine": "1.4"})

# ── Planning, App Store off ─────────────────────────────────────────────────
ipa(W / "setup" / "files" / "here.ipa", "com.example.here", "2.0")
ipa(W / "setup" / "files" / "newer.ipa", "com.example.newer", "2.0")
declared = {"ipa_dirs": ["ipas"], "apps": {
    "Here": {"source": "ipa", "path": "files/here.ipa"},
    "Newer": {"source": "ipa", "path": "files/newer.ipa"},
    "Mine": "com.example.mine",
    "Store": {"source": "appstore", "bundle_id": "com.example.store", "id": 7},
    "Unknown store": "https://apps.apple.com/app/id8",
    "By hand": {"source": "manual", "note": "from the desktop"},
    "Missing file": {"source": "ipa", "path": "files/absent.ipa"},
    "Addressed": {"source": "url", "url": "https://example.com/a.ipa", "bundle_id": "com.example.addr"},
    "Anonymous": "https://example.com/b.ipa",
    "Nowhere": "com.example.nowhere",
    "Tablet only": {"bundle_id": "com.example.tab", "devices": ["ipad"]},
}}
seed(apps={"com.example.here": app("Here", "2.0"), "com.example.newer": app("Newer", "1.0")})
dev, out = device()
m = manifest(declared, dev)
plan = apps.build_plan(m, dev, out)
equal("each app gets its action", {i.name: i.action for i in plan.items}, {
    "Here": "present", "Newer": "present", "Mine": "install", "Store": "pending", "Unknown store": "pending",
    "By hand": "pending", "Missing file": "pending", "Addressed": "install", "Anonymous": "install",
    "Nowhere": "pending"})
reasons = {i.name: i.reason for i in plan.items}
check("the store app says why it waits", "App Store installs are off" in reasons["Store"], reasons["Store"])
equal("a manual app carries its note", reasons["By hand"], "from the desktop")
check("a missing file is named", "absent.ipa" in reasons["Missing file"], reasons["Missing file"])
equal("--update takes the newer file",
      {i.name: i.action for i in apps.build_plan(m, dev, out, update=True).items if i.name in ("Here", "Newer")},
      {"Here": "present", "Newer": "update"})
equal("planning changes nothing on the device", changes(), [])

# What Eider is told to follow: apps on the device that a source lists, also
# where the .ipa here is newer than the source's.
real_fetch, apps.fetch_source = apps.fetch_source, lambda url: apps.parse_source({"apps": [
    entry("Here (Plus 1.1)", "2.1", "com.example.here"), entry("Mine", "1.2", "com.example.mine")]}, url)
seed(apps={"com.example.here": app("Here", "2.0"), "com.example.mine": app("Mine", "1.4"), "com.example.other": app("Other", "1.0")})
dev, out = device()
plan = apps.build_plan(manifest({"sources": ["https://example.com/s.json"], "ipa_dirs": ["ipas"], "apps": {
    "Here": "com.example.here", "Mine": "com.example.mine", "Other": "com.example.other",
    "Pinned": {"bundle_id": "com.example.here", "listed_as": "Here Lite"}}}, dev), dev, out,
    env=dict(os.environ, IOS_SETUP_OFFLINE="0"))
apps.fetch_source = real_fetch
equal("Eider is told of every app a source lists, by its listed name and installed version",
      [(o["bundleIdentifier"], o["name"], o["version"]) for o in apps.present_origins(plan)],
      [("com.example.here", "Here (Plus 1.1)", "2.0"), ("com.example.mine", "Mine", "1.4")])

# ── Installing ──────────────────────────────────────────────────────────────
target = ipa(W / "install" / "x.ipa", "com.example.x", "1.0")
seed()
dev, out = device()
clear_calls(); clear_marks()
mark_stub("lies-pymobiledevice3"); mark_stub("works-ideviceinstaller")
equal("a tool that exits 0 without installing is not believed; the next one is tried",
      apps.install_ipa(dev, target, "com.example.x", out), "ideviceinstaller")
equal("in that order, and no third", [c["tool"] for c in calls() if "install" in c["argv"]],
      ["pymobiledevice3", "ideviceinstaller"])
equal("the device tool is told which phone",
      ({c["udid"] for c in calls("pymobiledevice3") if c["argv"][:2] == ["apps", "install"]},
       calls("ideviceinstaller")[0]["argv"][:2]), ({UDID}, ["-u", UDID]))

seed(); clear_calls(); clear_marks()
dev, out = device()
equal("when none installs it is a failure", apps.install_ipa(dev, target, "com.example.x", out), None)
check("that names every tool tried", len(out.failures) == 1 and all(
    n in out.failures[0] for n in ("pymobiledevice3", "ideviceinstaller", "go-ios", "devicectl")), out.failures)
clear_calls()
apps.install_ipa(dev, target, "com.example.x", out, store=True)
equal("an App Store IPA goes to ideviceinstaller first and never to devicectl",
      [c["tool"] for c in calls() if "install" in c["argv"]], ["ideviceinstaller", "pymobiledevice3", "ios"])

seed(apps={"com.example.x": app("X", "1.0")}); clear_marks(); mark_stub("lies-pymobiledevice3")
dev, out = device()
equal("an old copy left in place is not an install of the new version",
      apps.install_ipa(dev, target, "com.example.x", out, expect_version="1.1"), None)

# ── The stage, dry and real ─────────────────────────────────────────────────
declared["apps"]["Mine"] = {"bundle_id": "com.example.mine", "sign": False}
declared["apps"].pop("Addressed")
seed(apps={"com.example.here": app("Here", "2.0"), "com.example.newer": app("Newer", "1.0")})
clear_marks(); mark_stub("works-pymobiledevice3"); clear_calls()
dev, out = device(dry_run=True)
declared["apps"]["Addressed"] = {"source": "url", "url": "https://example.com/a.ipa", "bundle_id": "com.example.addr"}
report = apps.run(manifest(declared, dev), dev, out)
equal("a dry run lists what would be installed, an address with no bundle id included",
      sorted(report["installed"]), ["Addressed", "Anonymous", "Mine"])
equal("calls no install tool and signs nothing", changes(), [])
check("and downloads nothing", not (W / "cache").exists())

declared["apps"].pop("Addressed")
declared["apps"].pop("Anonymous")  # an address is fetched in a real run, and a test fetches nothing
dev, out = device()
clear_calls()
report = apps.run(manifest(declared, dev), dev, out)
equal("a real run installs it (so the log would have shown a dry one)",
      (report["installed"], report["failed"], [c["argv"][:2] for c in changes()]),
      (["Mine"], [], [["apps", "install"]]))
check("what is left for the person carries its store link",
      any("https://apps.apple.com/app/id7" in line for line in report["pending"]), report["pending"])

# ── Capture's sorting ───────────────────────────────────────────────────────
seed(apps={
    "com.example.store": app("Twin"),
    "com.example.side": app("Twin", signer="Apple Development: owner@example.com"),
    "com.example.flight": app("Flight", signer="TestFlight Beta Distribution"),
    "com.apple.mobilesafari": app("Safari", kind="System"),
})
dev, out = device()
entries = apps.capture(dev, out)
equal("apps sort by who signed them", {e["bundle_id"]: e["source"] for e in entries.values()},
      {"com.example.store": "appstore", "com.example.side": "custom", "com.example.flight": "manual"})
equal("two apps of one name both survive", sorted(entries), ["Flight", "Twin", "Twin (2)"])
done()
EOF
