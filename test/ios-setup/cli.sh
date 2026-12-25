#!/usr/bin/env bash
#
# The command as a person runs it, against the stubbed device: a dry run of
# every stage, status, add and capture.
#
#   bash test/ios-setup/cli.sh
set -u
# shellcheck source-path=SCRIPTDIR source=fixtures/world.sh
. "$(dirname "${BASH_SOURCE[0]}")/fixtures/world.sh"

pass=0; fail=0
ok()  { pass=$((pass + 1)); printf 'PASS  %s\n' "$1"; }
bad() { fail=$((fail + 1)); printf 'FAIL  %s\n' "$1"; }
is()  { if [ "$2" = "$3" ]; then ok "$1"; else bad "$1 (want '$3', got '$2')"; fi; }
says()   { case "$2" in *"$3"*) ok "$1" ;; *) bad "$1 -- no '$3' in: $2" ;; esac; }
saysnt() { case "$2" in *"$3"*) bad "$1 -- '$3' is in: $2" ;; *) ok "$1" ;; esac; }
ios_setup() { python3 "$REPO/scripts/ios-setup.py" "$@" </dev/null 2>&1; }
# Prints a Python expression over the harness, for reading what was written.
ask() { python3 -c "import json; from harness import *; print($1)"; }

python3 - <<'EOF'
import json, plistlib
from harness import *

wid = {"iconType": "custom", "elementType": "widget", "gridSize": "small", "bundleIdentifier": "com.example.eider.ext",
       "containerBundleIdentifier": "com.example.eider", "widgetIdentifier": "W"}
seed(apps={
    "com.example.eider": app("Eider", signer="Apple Development: owner@example.com"),
    "com.example.store": app("Store App"),
    "com.example.flight": app("Flight", signer="TestFlight Beta Distribution"),
}, icon=[["com.example.store"], ["com.example.eider", wid, "com.example.flight"]])
put("accounts.json", [{"name": "Work", "type": "imap", "enabled": True, "addresses": ["owner@example.org"],
                       "server": "imap.example.org", "port": 993, "ssl": True}])
ipa(SETUP / "ipas" / "new.ipa", "com.example.new", "1.0", "New App")
(SETUP / "wifi.mobileconfig").write_bytes(plistlib.dumps(
    {"PayloadIdentifier": "com.example.wifi", "PayloadDisplayName": "Test Wi-Fi"}))
(SETUP / "layout-iphone.json").write_text(json.dumps(
    {"format": "ios-setup-layout", "version": 1, "dock": ["com.example.eider"], "pages": [["com.example.store"]]}))
(SETUP / "manifest.json").write_text(json.dumps({
    "version": 1,
    "ipa_dirs": ["ipas"],
    "apps": {"New App": {"bundle_id": "com.example.new", "sign": False}, "Store App": "com.example.store",
             "Absent": "https://apps.apple.com/app/id1"},
    "layout": {"iphone": "layout-iphone.json"},
    "profiles": ["wifi.mobileconfig"],
    "eider": {"bundle_id": "com.example.eider", "handover": True},
    "settings": {"notifications": {"enabled": True}},
    "mail": {"enabled": True},
    "backup": {"dir": "${SETUP_DIR}/backups"},
}))
EOF
mark_tools() { : > "$W/stub/works-pymobiledevice3"; }
mark_tools

# ── A dry run of everything ─────────────────────────────────────────────────
out="$(ios_setup --dry-run)"; is "a dry run of every stage exits 0" "$?" "0"
says "it says it is dry" "$out" "dry run: the device is read, nothing on it is changed"
says "it would send the profile" "$out" "would send the profile Test Wi-Fi"
says "it would install the new app" "$out" "would install new.ipa (com.example.new)"
says "it would hand Eider the setup" "$out" "would hand Eider"
says "it would write the Home Screen" "$out" "would write the Home Screen"
# The whole-run dry run reads over USB only; opening Settings to compare
# accounts is `ios-setup --dry-run mail`.
says "it says what the mail stage would read" "$out" "read the Mac's Mail accounts and options"
saysnt "no stage failed" "$out" "FAIL"
is "nothing was installed, pushed, sent or started" "$(ask 'changes()')" "[]"
is "the layout helper never ran" "$(ask 'calls("helper-python")')" "[]"
[ ! -e "$W/state/00000000-0000000000000001" ] && ok "no snapshot or profile was written" || bad "no snapshot or profile was written"
[ ! -e "$W/setup/backups" ] && ok "no backup folder was made" || bad "no backup folder was made"
: > "$W/stub/calls.jsonl"
ios_setup apply -n >/dev/null; is "the flag works after the subcommand too" "$(ask 'changes()')" "[]"
out="$(ios_setup -n --only apps)"; saysnt "--only leaves the other stages out" "$out" "==> Home Screen"
out="$(ios_setup -n --skip mail --skip eider)"; saysnt "--skip leaves a stage out" "$out" "==> Mail"

: > "$W/stub/calls.jsonl"
out="$(ios_setup --only apps)"; is "a real apps run exits 0" "$?" "0"
is "and installs through the logged tool" "$(ask '[c["argv"][:2] for c in changes()]')" "[['apps', 'install']]"

# ── Status ──────────────────────────────────────────────────────────────────
: > "$W/stub/calls.jsonl"
out="$(ios_setup status)"; is "status exits 0" "$?" "0"
says "status names the device" "$out" "testphone (iPhone16,1, 27.4, 00000001)"
says "status counts the apps" "$out" "apps: 2 present, 0 to install, 1 for you to install"
says "status compares the layout" "$out" "Home Screen: differs from the layout file"
says "status reads the backup settings" "$out" "backup encryption: on; iCloud Backup: on"
is "status changes nothing" "$(ask 'changes()')" "[]"
out="$(ios_setup doctor)"; is "doctor is status" "$?" "0"
out="$(ios_setup status --device nobody)"; is "a device that is not there fails" "$?" "1"
says "and names what is connected" "$out" "testphone"
python3 -c 'from harness import *; put("usbmux.json", [])'
out="$(ios_setup status)"; is "status without a device exits 1" "$?" "1"
says "and says how to connect one" "$out" "Connect it by cable"
says "and still reads the manifest" "$out" "3 app(s) declared"
python3 -c 'from harness import *; put("usbmux.json", [usb_entry(connection="Network"), usb_entry(), usb_entry("00000000-0000000000000002", "testpad", "iPad14,1")])'
out="$(ios_setup status)"; is "two devices and no name is refused" "$?" "1"
says "asking for --device" "$out" "name one with --device"
out="$(ios_setup status --device 00000002)"; says "a UDID's end picks one" "$out" "testpad"
python3 -c 'from harness import *; put("usbmux.json", [usb_entry()])'

# ── The notification commands parse, and say when there is nothing to do ────
out="$(ios_setup notifications undo)"; is "notifications undo with nothing on record exits 0" "$?" "0"
says "and says there is nothing to put back" "$out" "nothing to put back"
out="$(ios_setup notifications apply --turn-on --app "Store App")"
says "notifications apply takes --turn-on, and without WebDriverAgent leaves the app to the person" \
  "$out" "WebDriverAgent is not available"

# ── A dry run of the checklist ──────────────────────────────────────────────
ios_setup -n checklist --done face-id >/dev/null
[ ! -e "$W/state/00000000-0000000000000001/checklist.json" ] && ok "checklist --done records nothing in a dry run" \
  || bad "checklist --done records nothing in a dry run"

# ── add ─────────────────────────────────────────────────────────────────────
export IOS_SETUP_DIR="$W/add"
ios_setup -n add https://apps.apple.com/us/app/thing/id55 >/dev/null
[ ! -e "$W/add/manifest.json" ] && ok "add in a dry run writes nothing" || bad "add in a dry run writes nothing"
out="$(ios_setup add https://apps.apple.com/us/app/thing/id55 --name Thing)"; is "add takes an App Store link" "$?" "0"
is "and stores the store's number" "$(ask 'json.load(open(W/"add/manifest.json"))["apps"]["Thing"]')" \
  "{'source': 'appstore', 'id': 55}"
ipa_made="$(ask 'ipa(W/"home/ipas/tool.ipa", "com.example.tool", "1.0", "Tool")')"
ios_setup add "$ipa_made" --devices iphone >/dev/null; is "add takes an .ipa path" "$?" "0"
# shellcheck disable=SC2016
is "names it from the IPA and keeps the path portable" "$(ask 'json.load(open(W/"add/manifest.json"))["apps"]["Tool"]')" \
  "{'source': 'ipa', 'path': '"'${HOME}'"/ipas/tool.ipa', 'bundle_id': 'com.example.tool', 'devices': ['iphone']}"
is "earlier entries stay" "$(ask 'sorted(json.load(open(W/"add/manifest.json"))["apps"])')" "['Thing', 'Tool']"
ios_setup add https://example.com/x.ipa --name Addressed >/dev/null; is "add takes an .ipa address" "$?" "0"
ios_setup add com.example.bare >/dev/null; is "add takes a bundle id" "$?" "0"
out="$(ios_setup add "$W/nothing.ipa")"; is "add of a missing file fails" "$?" "1"
says "with a message" "$out" "not a readable IPA"
out="$(ios_setup add "no such thing")"; is "add of nonsense fails" "$?" "1"
out="$(ios_setup status)"; says "what add wrote loads again" "$out" "apps: "

# ── capture ─────────────────────────────────────────────────────────────────
export IOS_SETUP_DIR="$W/capture"
ios_setup -n capture >/dev/null
[ ! -e "$W/capture/manifest.json" ] && [ ! -e "$W/capture/layout-iphone.json" ] \
  && ok "capture in a dry run writes nothing" || bad "capture in a dry run writes nothing"
out="$(ios_setup capture)"; is "capture exits 0" "$?" "0"
is "capture sorts apps by their signer" \
  "$(ask 'sorted((e["bundle_id"], e["source"]) for e in json.load(open(W/"capture/manifest.json"))["apps"].values())')" \
  "[('com.example.eider', 'custom'), ('com.example.flight', 'manual'), ('com.example.new', 'custom'), ('com.example.store', 'appstore')]"
is "and names the layout for this class" "$(ask 'json.load(open(W/"capture/manifest.json"))["layout"]')" \
  "{'iphone': 'layout-iphone.json'}"
is "and writes that layout" "$(ask 'json.load(open(W/"capture/layout-iphone.json"))["dock"]')" "['com.example.store']"
out="$(ios_setup capture)"; says "a second capture adds nothing" "$out" "0 new app(s) added"

# A second capture must never replace what the owner wrote.
python3 - <<'EOF'
import json
from harness import *
path = W / "capture" / "manifest.json"
data = json.loads(path.read_text())
data["apps"] = {
    "Eider": {"source": "url", "url": "https://example.com/eider.ipa"},
    "Store App": "https://apps.apple.com/app/id9",
    "Flight": {"bundle_id": "com.example.another-flight"},
}
path.write_text(json.dumps(data))
EOF
ios_setup capture >/dev/null; is "capture over an edited manifest exits 0" "$?" "0"
is "an entry written without a bundle id is kept as it was" \
  "$(ask 'json.load(open(W/"capture/manifest.json"))["apps"]["Eider"]["url"]')" "https://example.com/eider.ipa"
is "so is an App Store link" "$(ask 'json.load(open(W/"capture/manifest.json"))["apps"]["Store App"]')" \
  "https://apps.apple.com/app/id9"
is "and another app of the same name" \
  "$(ask 'json.load(open(W/"capture/manifest.json"))["apps"]["Flight"]["bundle_id"]')" "com.example.another-flight"
is "while the device's own goes in beside it" \
  "$(ask 'json.load(open(W/"capture/manifest.json"))["apps"].get("Flight (2)", {}).get("bundle_id")')" "com.example.flight"

printf '%d passed, %d failed\n' "$pass" "$fail"
[ "$fail" -eq 0 ]
