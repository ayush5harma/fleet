#!/usr/bin/env bash
#
# The manifest: layering, shorthands, refusals, which device block applies, and
# that the two data files ios-setup ships with pass their own rules.
#
#   bash test/ios-setup/manifest.sh
set -u
# shellcheck source-path=SCRIPTDIR source=fixtures/world.sh
. "$(dirname "${BASH_SOURCE[0]}")/fixtures/world.sh"

python3 - <<'EOF'
import json, os
from harness import *
from iossetup.manifest import load, match_device, normalise_app, setup_dir, validate
from iossetup.util import expand

base = W / "base.json"
base.write_text(json.dumps({
    "_comment": "dropped", "version": 1,
    "appstore": {"_comment": "dropped too", "method": "none", "country": "us", "parallel": 3},
    "apps": {"From base": "com.example.base", "Removed": "com.example.removed"},
    "backup": {"keep": 1, "part_size_mb": 2048},
}))
owner = {
    "appstore": {"country": "in", "parallel": None, "_why": "comment"},
    "apps": {"Removed": None, "Mine": "com.example.mine"},
    "profiles": ["a.mobileconfig"],
    "devices": {
        "_note": "not a device",
        "phone": {"match": {"class": "iphone"}, "backup": {"keep": 3}, "profiles": ["b.mobileconfig"],
                  "apps": {"Only here": "com.example.phone", "From base": None}},
        "pad": {"match": {"class": "ipad"}, "backup": {"keep": 9}},
    },
}
dev = {"udid": UDID, "name": NAME, "class": "iphone"}
class D:
    def identity(self): return dev

m = manifest(owner, D(), base=base)
equal("layers are base, owner, then the device block",
      [os.path.basename(x) for x in m.layers], ["base.json", "manifest.json", "devices.phone"])
equal("the owner replaces one key and keeps its siblings", (m["appstore"]["country"], m["appstore"]["method"]), ("in", "none"))
check("null removes a key", "parallel" not in m["appstore"])
equal("null removes an app, the block adds and removes apps", sorted(m.apps), ["Mine", "Only here"])
equal("the device block wins over the owner", m["backup"]["keep"], 3)
equal("a block merges into a dict, not over it", m["backup"]["part_size_mb"], 2048)
equal("a list is replaced, not appended", m["profiles"], ["b.mobileconfig"])
def commented(value):
    if isinstance(value, dict):
        return [k for k in value if k.startswith("_")] + [x for v in value.values() for x in commented(v)]
    return [x for v in value for x in commented(v)] if isinstance(value, list) else []
equal("keys that start with _ are dropped everywhere", commented(m.data), [])
equal("no device means no block", manifest(owner, base=base)["backup"]["keep"], 1)

# ── Refusals ────────────────────────────────────────────────────────────────
refuses("an unknown top-level key is refused by name", lambda: manifest({"aps": {}}), "unknown key", "aps")
refuses("an unknown key in a device block is refused by name",
        lambda: manifest({"devices": {"p": {"match": {"class": "iphone"}, "lay_out": {}}}}), "devices.p", "lay_out")
refuses("a device block without a match", lambda: manifest({"devices": {"p": {}}}), "match")
refuses("an unsupported version", lambda: manifest({"version": 2}), "version 2")
refuses("apps of the wrong type", lambda: manifest({"apps": []}), "apps")
refuses("a wrong type inside a device block is refused, not a crash",
        lambda: manifest({"devices": {"p": {"match": {"class": "iphone"}, "apps": []}}}, D()), "devices.p", "apps")
refuses("an unknown appstore method", lambda: manifest({"appstore": {"method": "guess"}}), "guess")
refuses("a source that is not https", lambda: manifest({"sources": ["http://example.com/s.json"]}), "https")
(SETUP / "manifest.json").write_text("{ not json")
refuses("a manifest that is not JSON", lambda: load(SETUP, None), "not valid JSON")
(SETUP / "manifest.json").unlink()
refuses("a missing manifest says how to make one", lambda: load(SETUP, None, require_owner=True), "ios-setup capture")

# ── Shorthands ──────────────────────────────────────────────────────────────
def short(text):
    out = normalise_app("X", text); out.pop("name"); return out
equal("an App Store link", short("https://apps.apple.com/us/app/some-app/id123456"), {"source": "appstore", "id": 123456})
equal("an App Store link without country or name", short("https://apps.apple.com/app/id42"), {"source": "appstore", "id": 42})
equal("an .ipa path", short("${HOME}/ipas/a.ipa"), {"source": "ipa", "path": "${HOME}/ipas/a.ipa"})
equal("an https .ipa address, query and all", short("https://example.com/a.ipa?v=2"),
      {"source": "url", "url": "https://example.com/a.ipa?v=2"})
equal("a bundle identifier", short("com.example.app"), {"source": "custom", "bundle_id": "com.example.app"})
refuses("a string that is none of them", lambda: normalise_app("X", "some app"), "apps.X", "some app")
equal("the source is inferred from the fields", normalise_app("X", {"path": "a.ipa"})["source"], "ipa")
refuses("an unknown app field", lambda: normalise_app("X", {"bundle_id": "com.example.a", "sha": "1"}), "sha")
refuses("a short SHA-256", lambda: normalise_app("X", {"url": "https://example.com/a.ipa", "sha256": "ab"}), "64")
refuses("an App Store id given as text", lambda: normalise_app("X", {"source": "appstore", "id": "1"}), "number")
refuses("a url app over http", lambda: normalise_app("X", {"source": "url", "url": "http://example.com/a.ipa"}), "https")

m = manifest({"apps": {"a": "com.example.a", "b": {"bundle_id": "com.example.b", "devices": ["ipad"]},
                       "c": {"bundle_id": "com.example.c", "devices": ["phone"]}},
              "devices": {"phone": {"match": {"udid": UDID}}}}, D())
equal("apps are filtered by device class and label", sorted(m.apps_for("iphone")), ["a", "c"])

# ── Which block ─────────────────────────────────────────────────────────────
blocks = {"by-class": {"match": {"class": "iphone"}}, "by-name": {"match": {"name": NAME}},
          "by-udid": {"match": {"udid": UDID.upper()}}, "_c": "comment"}
which = lambda b: match_device(b, UDID, NAME, "iphone")
equal("a udid match beats name and class, whatever its case", which(blocks), "by-udid")
blocks.pop("by-udid")
equal("a name match beats a class match", which(blocks), "by-name")
blocks.pop("by-name")
equal("a class match is last", which(blocks), "by-class")
equal("nothing matches", match_device(blocks, UDID, NAME, "ipad"), None)
refuses("two blocks at one rank are an error naming both",
        lambda: which({"one": {"match": {"class": "iphone"}}, "two": {"match": {"class": "iphone"}}}), "one, two")
equal("a udid block for another phone is not taken by its name",
      which({"other": {"match": {"udid": "f" * 24, "name": NAME}}}), None)

# ── Folders and variables ───────────────────────────────────────────────────
equal("--dir beats IOS_SETUP_DIR", str(setup_dir("/x/dir")), "/x/dir")
equal("IOS_SETUP_DIR is next", str(setup_dir(None)), str(SETUP))
(W / "paths.env").write_text(f"SC_IOS_SETUP_DIR='{W}/declared'\n")
equal("then what the Mac declares", str(setup_dir(None, {"SC_PATHS_ENV": str(W / "paths.env"), "HOME": "/h"})), f"{W}/declared")
equal("then ~/.config/ios-setup", str(setup_dir(None, {"SC_PATHS_ENV": str(W / "none"), "HOME": "/h"})), "/h/.config/ios-setup")
refuses("an undeclared variable is an error, never empty", lambda: expand("${SC_NOPE}/f", {}), "SC_NOPE")

# ── What ships ──────────────────────────────────────────────────────────────
shipped = json.loads((REPO / "ios-setup.json").read_text())
os.environ.pop("IOS_SETUP_BASE")
(SETUP / "manifest.json").unlink()
loaded = load(SETUP, None)
equal("the shipped base loads and is the only layer", [os.path.basename(x) for x in loaded.layers], ["ios-setup.json"])
equal("the App Store method is off as shipped", loaded["appstore"]["method"], "none")
notes = loaded["settings"]["notifications"]
check("per-app notification changes are off as shipped", notes["enabled"] is False)
check("the shipped base hands nothing to Eider", loaded["eider"]["handover"] is False)
used = set(notes["categories"].values()) | set(notes["apps"].values()) | {notes["default"], notes["dock_folders"]}
equal("every profile the shipped policy names is defined", used - set(notes["profiles"]) - {"keep", None}, set())

data = json.loads((REPO / "ios-checklist.json").read_text())
ids = [i["id"] for i in data["items"]]
equal("checklist ids are unique", len(ids), len(set(ids)))
equal("every checklist group is titled", {i.get("group") for i in data["items"]} - {g["id"] for g in data["groups"]}, set())
check("every checklist item has a title", all(i.get("title") for i in data["items"]))
done()
EOF
