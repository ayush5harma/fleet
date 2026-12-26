#!/usr/bin/env bash
# `.ipa` entries left the app list on 2026-12-27. From 2026-11-11 an entry
# ending in `.ipa` was built for the Mac by ipa-install-on-mac at every
# changed file. Eider (github.com/ayush5harma/eider) replaced that tool and is
# an app with its own library, names and updates, so iOS apps are installed
# with it, not from the app list.
#
#   bash test/installer-run-ipa/run-all.sh
#
# What is left to hold: fetch-installers names Eider for such an entry and
# caches nothing, without counting a failure; install-apps removes an `.ipa`
# an earlier version cached, runs nothing for it, and never uninstalls an
# app the old kind installed -- neither while its entry is still listed nor
# after the entry is taken out, when its record is dropped and the app stays.
#
# Everything is scratch: HOME, APPS_ROOT and the cache under a mktemp root, a
# stub `eider` and `ipa-install-on-mac` on PATH that only record being run,
# no network, no /Applications, no root.
set -u
W="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
T="$(mktemp -d)"
trap 'rm -rf "$T"' EXIT
PASS=0; FAIL=0
ok()  { PASS=$((PASS+1)); printf '  PASS  %s\n' "$1"; }
bad() { FAIL=$((FAIL+1)); printf '  FAIL  %s\n' "$1"; }
says()  { case "$2" in *"$3"*) ok "$1" ;; *) bad "$1 -- no '$3' in: $2" ;; esac; }
never() { case "$2" in *"$3"*) bad "$1 -- '$3' in: $2" ;; *) ok "$1" ;; esac; }

APP=$'‎Fake.app'                     # the name the old tool gave (a leading U+200E)
mkdir -p "$T/bin" "$T/home" "$T/apps" "$T/cache/ScratchHost" "$T/src" "$T/tmp"
STATE="$T/home/.local/state/nix-app-installer"
REC="$STATE/installed/ScratchHost__Fake.ipa"

for tool in eider ipa-install-on-mac; do
  printf '#!/bin/bash\necho "%s $*" >> "%s"\n' "$tool" "$T/runs" > "$T/bin/$tool"; chmod +x "$T/bin/$tool"
done

make_ipa() {   # make_ipa <out>: a real .ipa over the 1 MB download floor
  local d="$T/build.$$"; rm -rf "$d"; mkdir -p "$d/Payload/Fake.app"
  printf '<plist version="1.0"><dict><key>CFBundleIdentifier</key><string>test.fake</string></dict></plist>\n' \
    > "$d/Payload/Fake.app/Info.plist"
  head -c 1200000 /dev/urandom > "$d/Payload/Fake.app/blob"
  rm -f "$1"; (cd "$d" && /usr/bin/zip -qr "$1" Payload); rm -rf "$d"
}

manifest() {   # manifest <with|without> the .ipa entry
  local entry=""
  [ "$1" = with ] && entry="\"ScratchHost/Fake.ipa\": { \"path\": \"$T/src/Fake.ipa\", \"ipa_args\": [\"--mac-idiom\"], \"produces\": [\"\\u200eFake.app\"] }"
  cat > "$T/manifest.json" <<JSON
{
  "apps": { $entry },
  "unmanaged": { "common": { "leave": [] }, "ScratchHost": { "mode": "report", "leave": [] } }
}
JSON
}
fetch() {
  HOME="$T/home" APPS_ROOT="$T/apps" TMPDIR="$T/tmp" PATH="$T/bin:$PATH" \
    bash "$W/scripts/fetch-installers.sh" --no-manual --host ScratchHost --only ScratchHost/Fake.ipa \
    "$T/manifest.json" "$T/cache" 2>&1
}
install() {
  HOME="$T/home" APPS_ROOT="$T/apps" TMPDIR="$T/tmp" PATH="$T/bin:$PATH" \
    bash "$W/scripts/install-apps.sh" --manifest "$T/manifest.json" --host ScratchHost "$T/cache" 2>&1
}

echo "================ fetch"
manifest with; make_ipa "$T/src/Fake.ipa"
out=$(fetch); rc=$?
says "an .ipa entry is pointed at Eider" "$out" "iOS apps are installed with Eider"
says "  ...with where to get it" "$out" "github.com/ayush5harma/eider"
[ ! -e "$T/cache/ScratchHost/Fake.ipa" ] && ok "  ...and nothing is cached" || bad "  ...the .ipa was cached"
[ "$rc" -eq 0 ] && ok "  ...and the run does not fail" || bad "  ...fetch exited $rc: $out"
never "  ...nor count a failure" "$out" "1 failed"
[ -f "$T/src/Fake.ipa" ] && ok "  ...and the source file is left in place" || bad "  ...the source .ipa is gone"

echo "================ install: an .ipa an earlier version cached"
cp "$T/src/Fake.ipa" "$T/cache/ScratchHost/Fake.ipa"
out=$(install); rc=$?
says "it is named with the pointer to Eider" "$out" "iOS apps are installed with Eider"
[ ! -e "$T/cache/ScratchHost/Fake.ipa" ] && ok "  ...and removed from the cache" || bad "  ...the .ipa is still cached"
[ ! -e "$T/runs" ] && ok "  ...and no tool ran for it" || bad "  ...a tool ran: $(cat "$T/runs")"
[ ! -e "$REC" ] && ok "  ...and nothing is recorded" || bad "  ...a record was written"
says "  ...and nothing failed" "$out" " 0 failed,"
[ "$rc" -eq 0 ] && ok "  ...and the run exits 0" || bad "  ...install-apps exited $rc"

echo "================ install: an app the old kind installed"
# The record the old kind wrote, for a bundle that is still in the apps folder.
mkdir -p "$T/apps/$APP" "$STATE/installed"
printf 'sha=0000\nfp=1:1\napp=%s\n' "$APP" > "$REC"
out=$(install)
[ -d "$T/apps/$APP" ] && ok "with its entry still listed, the app stays" || bad "the app was removed: $out"
says "  ...and nothing is uninstalled" "$out" " 0 uninstalled,"
manifest without
out=$(install)
[ -d "$T/apps/$APP" ] && ok "with its entry taken out, the app still stays" || bad "the app was uninstalled: $out"
says "  ...and the run says whose it is now" "$out" "iOS apps are Eider's now"
says "  ...and nothing is uninstalled" "$out" " 0 uninstalled,"
[ ! -e "$REC" ] && ok "  ...and its record is dropped" || bad "  ...the record is still there"
[ ! -d "$T/home/.Trash/$APP" ] && ok "  ...and nothing went to the Trash" || bad "  ...the app is in the Trash"

echo "$PASS passed, $FAIL failed"
[ "$FAIL" -eq 0 ]
