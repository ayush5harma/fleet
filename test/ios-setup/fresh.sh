#!/usr/bin/env bash
#
# A freshly erased device: the records of earlier runs keep its UDID, so
# something else has to say they are old; and a run begins with what is
# missing and ends with what is still the person's.
#
#   bash test/ios-setup/fresh.sh
set -u
# shellcheck source-path=SCRIPTDIR source=fixtures/world.sh
. "$(dirname "${BASH_SOURCE[0]}")/fixtures/world.sh"

python3 - <<'PY'
import json
import os
from harness import *
from fake_wda import FakeWda
from iossetup import cli, records, settings

WDA = "com.facebook.WebDriverAgentRunner.xctrunner"
folder = W / "state" / UDID
LETTERS = "abcdef"
everything = {WDA: app("WDA"), **{f"com.example.{n}": app(n) for n in LETTERS}}
m = manifest({})


def write_records(token="", letters=LETTERS):
    for path in folder.glob("*") if folder.is_dir() else []:
        path.unlink()
    folder.mkdir(parents=True, exist_ok=True)
    entry = {"profile": "off", "before": {"allow": True}, "on": "2026-01-01", "want": {"allow": False}}
    (folder / "notifications.json").write_text(json.dumps({f"com.example.{n}": entry for n in letters}))
    (folder / "checklist.json").write_text(json.dumps({"face-id": {"state": "done", "on": "2026-01-01"}}))
    if token:
        (folder / "mark").write_text(token + "\n")


def look(apps=everything, media=None, token="", dry=False, letters=LETTERS, **how):
    write_records(token, letters)
    seed(apps=apps)
    (STUB / "media.json").unlink(missing_ok=True)
    if media is not None:
        put("media.json", media)
    clear_calls()
    dev, out = device(dry_run=dry)
    records.check(dev, out, **how)
    return dev, out.out.getvalue()


def used():
    return (folder / "notifications.json").is_file()


def kept():
    return sorted(p.name.split(".before-")[0] for p in folder.glob("*.before-*"))


BOTH = ["checklist.json", "notifications.json"]

# ── Records made before there was a mark ────────────────────────────────────
def only(letters):
    return {f"com.example.{n}": app(n) for n in letters}


dev, text = look(media=[])
check("records nothing contradicts are used", used() and "using the records" in text, text)
check("but are called unproven, naming --fresh", "no mark proves" in text and "--fresh" in text, text)
equal("the check writes nothing to the device", changes(), [])
_, text = look(apps=only("ab"), media=[])
check("most of six recorded apps gone: set aside and kept", not used() and kept() == BOTH
      and "4 of the 6 apps" in text, (kept(), text))
_, text = look(apps=only("a"), media=[], letters="abcd")
check("too few records to say so: kept", used() and kept() == [] and "--fresh" in text, text)
look(apps={k: v for k, v in everything.items() if k != WDA}, media=[])
check("a missing WebDriverAgent alone is not an erase", used() and kept() == [])

# ── Records with a mark ─────────────────────────────────────────────────────
_, text = look(media=[], token="1234")
check("a device without the mark was erased, whatever its apps say", not used() and "no longer carries" in text, text)
check("and the old token is dropped", not (folder / "mark").exists())
_, text = look(apps={}, media=[records.MARK_PREFIX + "1234"], token="1234")
check("a device with the mark keeps its records", used() and "carries their mark" in text, text)
equal("and is not written again", changes(), [])
_, text = look(token="1234")  # no media.json: the files cannot be listed
check("files that cannot be listed leave it to the apps", used() and "no mark proves" in text, text)

# ── Only records a run wrote itself are ever marked ─────────────────────────
screen = {"name": "a", "allow": True, "row": True, "by_id": True, "late": 0, "flat": False, "stuck": [],
          "controls": {"sounds": True}}
phone = {f"com.example.{n}": dict(screen, name=n, controls={"sounds": True}) for n in "ab"}
fake = FakeWda(phone)
os.environ["IOS_SETUP_WDA_URL"] = fake.url
off = manifest({"settings": {"notifications": {"enabled": True, "default": "off", "profiles": {"off": {"allow": False}}}}})


def apply(records_of="", checklist=False, media=()):
    for path in folder.glob("*") if folder.is_dir() else []:
        path.unlink()
    folder.mkdir(parents=True, exist_ok=True)
    if records_of:
        entry = {"profile": "off", "before": {"allow": True}, "want": {"allow": False}}
        (folder / "notifications.json").write_text(json.dumps({f"com.example.{n}": entry for n in records_of}))
    if checklist:
        (folder / "checklist.json").write_text(json.dumps({"face-id": {"state": "done", "on": "2026-01-01"}}))
    for entry in phone.values():
        entry["allow"] = True
    seed(apps={f"com.example.{n}": app(n) for n in "ab"})
    put("media.json", list(media))
    clear_calls()
    dev, out = device()
    settings.apply_plan(off, dev, out)
    return out.out.getvalue()


def marked():
    return (folder / "mark").is_file()


apply()
check("records a run wrote from nothing are marked", marked() and used())
apply(records_of="a")
check("a run that added to unproven records does not mark them", not marked()
      and len(json.loads((folder / "notifications.json").read_text())) == 2)
apply(records_of="ab")
check("nor one that found every app settled", not marked())
apply(checklist=True)
check("unproven checklist answers keep new records unmarked", used() and not marked())
mark_stub("afc-push-fails")
text = apply()
check("a mark that could not be left is said, with --fresh", not marked()
      and "could not leave the mark" in text and "--fresh" in text, text)
(STUB / "afc-push-fails").unlink()
fake.close()
del os.environ["IOS_SETUP_WDA_URL"]

# ── --fresh, and a dry run ──────────────────────────────────────────────────
_, text = look(media=[records.MARK_PREFIX + "1234"], token="1234", fresh=True)
check("--fresh sets aside records that look right", not used() and kept() == BOTH and "--fresh" in text, text)
dev, text = look(apps={}, media=[], dry=True)
check("a dry run renames nothing and says what a real run would do", used() and kept() == []
      and "a real run would set them aside" in text, text)
equal("and writes nothing to the device", changes(), [])
equal("its checklist answers do not count", settings.checklist_state(dev), {})
dry_out = ui()
dev.runner.ui = dry_out
equal("and undo has nothing to put back", settings.undo(m, dev, dry_out)["apps"], 0)

# ── undo on a fresh device ──────────────────────────────────────────────────
dev, text = look(media=[], token="1234")
clear_calls()
equal("undo writes no old value onto an erased device", settings.undo(m, dev, ui())["apps"], 0)
equal("and touches nothing", changes(), [])

# ── What counts as unfinished ───────────────────────────────────────────────
seed(apps={"com.example.eider": app("Eider")})
dev, _ = device()
on = manifest({"eider": {"bundle_id": "com.example.eider", "handover": True}})
equal("a run with nothing left over", cli.unfinished(on, dev, {"eider": True, "apps": {"not_found": []}}), [])
equal("an Eider that never answered is not a success", cli.unfinished(on, dev, {"eider": False}),
      ["Eider did not confirm the hand-over"])
equal("nor an app found nowhere, or one left without its settings",
      cli.unfinished(on, dev, {"apps": {"not_found": ["Ghost"]}, "settings": {"notifications": {"problems": 2}}}),
      ["1 app(s) of yours have no install file", "2 app(s) did not get their notification settings"])
done()
PY
fresh=$?

# ── The full run, as a person sees it ───────────────────────────────────────
pass=0; fail=0
ok()  { pass=$((pass + 1)); printf 'PASS  %s\n' "$1"; }
bad() { fail=$((fail + 1)); printf 'FAIL  %s\n' "$1"; }
is()  { if [ "$2" = "$3" ]; then ok "$1"; else bad "$1 (want '$3', got '$2')"; fi; }
says()   { case "$2" in *"$3"*) ok "$1" ;; *) bad "$1 -- no '$3' in: $2" ;; esac; }
saysnt() { case "$2" in *"$3"*) bad "$1 -- '$3' is in: $2" ;; *) ok "$1" ;; esac; }
ios_setup() { python3 "$REPO/scripts/ios-setup.py" "$@" </dev/null 2>&1; }

# Writes the manifest for one case; the argument is Eider's installed version.
world() {
  python3 - "$1" <<'PY'
import json
import sys
from harness import *

seed(apps={"com.example.eider": app("Eider", sys.argv[1])})
put("media.json", [])
(STUB / "developer-mode-off").write_text("")
(SETUP / "manifest.json").write_text(json.dumps({
    "version": 1,
    "apps": {"Ghost": "com.example.ghost"},
    "eider": {"bundle_id": "com.example.eider", "handover": True},
    "settings": {"notifications": {"enabled": True}},
}))
put("result.json", {"format": "eider-setup-result", "ok": True, "importedAt": "2099-01-01T00:00:00+00:00"})
PY
}

world 0.2.2
out="$(ios_setup --dry-run)"; is "a dry run with things missing still exits 0" "$?" "0"
says "it names Developer Mode" "$out" "Developer Mode is off"
says "and WebDriverAgent" "$out" "WebDriverAgent is not on the device: no notification settings will be set"
says "and an Eider that cannot read the hand-over" "$out" "Eider 0.2.2 (installed)"
says "and the app found nowhere" "$out" "no install file in any source or ipa_dirs"
is "WebDriverAgent is in the closing list once" "$(printf '%s' "${out##*Still to do by hand}" | grep -c WebDriverAgent)" "1"
says "and that sources were not read" "$out" "a source was not read"
says "and ends with what is left" "$out" "==> Still to do by hand"
before="${out%%==> Apps*}"
says "all of it before the first stage" "$before" "Developer Mode is off"
saysnt "nothing about the hand-over is claimed for a dry run" "$out" "exit status 1"

out="$(ios_setup --only apps)"; is "an app found nowhere ends a real run unfinished" "$?" "1"
says "saying why" "$out" "not everything asked for is done (exit status 1): 1 app(s) of yours have no install file"
says "and listing it" "$out" "- find an install file for: Ghost"

# Records that most of the phone contradicts, and an answer to one checklist item.
records_dir="$W/state/00000000-0000000000000001"
old_records() {
  rm -rf "$records_dir"; mkdir -p "$records_dir"
  printf '{"a.b":{},"a.c":{},"a.d":{},"a.e":{},"a.f":{}}' > "$records_dir/notifications.json"
  printf '{"face-id":{"state":"done","on":"2026-01-01"}}' > "$records_dir/checklist.json"
}
renamed() { find "$records_dir" -name '*.before-*' | grep -c . ; }

world 0.3.0
old_records
ios_setup --only apps >/dev/null; is "a run that reads no records leaves them" "$(renamed)" "0"
ios_setup --only apps --fresh >/dev/null; is "unless --fresh asks" "$(renamed)" "2"
old_records
out="$(ios_setup status)"; is "status renames nothing" "$(renamed)" "0"
says "but says the records are stale" "$out" "a real run would set them aside"
open_stale="$(printf '%s\n' "$out" | grep -o 'checklist: [0-9]* item')"
rm -rf "$records_dir"
open_none="$(ios_setup status | grep -o 'checklist: [0-9]* item')"
is "and does not count their answers" "$open_stale" "$open_none"
old_records
ios_setup --only settings >/dev/null; is "the settings stage sets them aside" "$(renamed)" "2"

world 0.3.0
out="$(ios_setup --only eider)"; is "a hand-over Eider confirms is a success" "$?" "0"
saysnt "and a later Eider is not doubted" "$out" "do not read the hand-over"
out="$(ios_setup --fresh --only layout)"; is "--fresh is taken by the full run" "$?" "0"
says "and says there was nothing to set aside" "$out" "no records of earlier runs"
out="$(ios_setup --help)"; says "--help shows it" "$out" "--fresh"

printf '%d passed, %d failed\n' "$pass" "$fail"
[ "$fail" -eq 0 ] && [ "$fresh" -eq 0 ]
