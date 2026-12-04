#!/usr/bin/env bash
# fetch-installers' version gate for a custom `file` .dmg, offline.
#
#   bash test/installer-file-version/run-all.sh
#
# WHY (2026-09-26). A `file` entry was decided by `file|<size>|<mtime>` alone,
# so an iCloud re-download or a touch of the SAME dmg read as a new file:
# copied into the cache and reinstalled over the identical version on the
# next switch. The rule now is that an installed dmg app is replaced only by a
# strictly newer one. These cases pin it: newer installs, same-version-new-
# mtime and older do not, a missing app installs without a mount, and an
# unreadable version (a dmg that will not attach, an app with no version
# keys, an attach that hangs) falls back to the fingerprint instead of
# guessing. A pkg `file` entry must be untouched by all of it.
#
# Everything is scratch: tiny dmgs built with `hdiutil makehybrid` (0.05 s;
# `hdiutil create -srcfolder` took 15 s each), HOME and APPS_ROOT under a
# mktemp root, TMPDIR there too so the mountpoints can be checked for leaks,
# and an `hdiutil` wrapper first on PATH that logs each call before handing it
# to the real one. No network, no /Applications, no root, nothing installed.
set -u
W="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
FI="$W/scripts/fetch-installers.sh"
T="$(mktemp -d)"
cleanup() {
  # A leaked mount would make rm -rf descend into it; detach first.
  mount | awk -v t="$T" 'index($0, t) { sub(/ on .*/, ""); print }' |
    while IFS= read -r dev; do /usr/bin/hdiutil detach "$dev" -force -quiet 2>/dev/null; done
  rm -rf "$T"
}
trap cleanup EXIT
PASS=0; FAIL=0
ok()    { PASS=$((PASS+1)); printf '  PASS  %s\n' "$1"; }
bad()   { FAIL=$((FAIL+1)); printf '  FAIL  %s\n' "$1"; }
says()  { case "$2" in *"$3"*) ok "$1" ;; *) bad "$1 -- no '$3' in: $2" ;; esac; }
saysnt(){ case "$2" in *"$3"*) bad "$1 -- '$3' is in: $2" ;; *) ok "$1" ;; esac; }

mkdir -p "$T/bin" "$T/home" "$T/apps" "$T/cache" "$T/src" "$T/tmp"
REC="$T/home/.local/state/nix-app-installer/installed"
DMG="$T/src/Foo.dmg"
CALLS="$T/hdiutil.calls"
{
  printf '#!/bin/bash\n'
  printf 'printf "%%s\\n" "$1" >> "%s"\n' "$CALLS"
  # HDIUTIL_HANG: an attach that never returns, for the bound.
  printf 'if [ "$1" = attach ] && [ -n "${HDIUTIL_HANG:-}" ]; then exec /bin/sleep 60; fi\n'
  printf 'exec /usr/bin/hdiutil "$@"\n'
} > "$T/bin/hdiutil"
chmod +x "$T/bin/hdiutil"
SHAS="$T/shasum.calls"
shasum() { printf 'x\n' >> "$SHAS"; /usr/bin/shasum "$@"; }
export SHAS
export -f shasum

cat > "$T/manifest.json" <<JSON
{
  "apps": {
    "ScratchHost/Foo.dmg":    { "path": "$DMG", "produces": [ "Foo.app" ] },
    "ScratchHost/Bare.dmg":   { "path": "$T/src/Bare.dmg" },
    "ScratchHost/Pinned.dmg": { "path": "$DMG", "produces": [ "Foo.app" ], "sha256": "0000000000000000000000000000000000000000000000000000000000000000" },
    "ScratchHost/Tool.pkg":   { "path": "$T/src/Tool.pkg", "produces": [ "Foo.app" ] }
  }
}
JSON

plist() {   # plist <app-dir> <short|-> <build|->: '-' leaves the key out
  mkdir -p "$1/Contents"
  rm -f "$1/Contents/Info.plist"
  /usr/libexec/PlistBuddy -c 'Add :CFBundleName string Foo' "$1/Contents/Info.plist" >/dev/null
  [ "$2" = - ] || /usr/libexec/PlistBuddy -c "Add :CFBundleShortVersionString string $2" "$1/Contents/Info.plist"
  [ "$3" = - ] || /usr/libexec/PlistBuddy -c "Add :CFBundleVersion string $3" "$1/Contents/Info.plist"
}
# Each image gets its own mtime: makehybrid writes same-size images, and two
# built within one second share size|mtime, the fingerprint the cache is
# keyed on -- a collision the real fingerprint has always had, not a case.
N=0
# LAYOUT=vendor: the app one level down beside an `Applications` alias, the
# drag-install shape; the alias points at the INSTALLED apps, so a probe that
# follows it reads the installed version back (review, 2026-09-26).
# FILL=1: pad past verify_download's 1 MB floor so a live copy can succeed.
make_dmg() {   # make_dmg <short|-> <build|->
  rm -rf "$T/stage" "$DMG"
  if [ "${LAYOUT:-}" = vendor ]; then
    plist "$T/stage/Vendor/Foo.app" "$1" "$2"
    ln -s "$T/apps" "$T/stage/Applications"
  else
    plist "$T/stage/Foo.app" "$1" "$2"
  fi
  [ -z "${FILL:-}" ] || head -c 2000000 /dev/urandom > "$T/stage/filler"
  /usr/bin/hdiutil makehybrid -quiet -hfs -hfs-volume-name Foo -o "$DMG" "$T/stage"
  # A live copy goes through verify_download's `hdiutil imageinfo`, which a
  # raw hybrid image fails; UDIF passes.
  if [ -n "${FILL:-}" ]; then
    /usr/bin/hdiutil convert -quiet "$DMG" -format UDRO -o "$T/conv.dmg" && mv "$T/conv.dmg" "$DMG"
  fi
  N=$((N + 1)); touch -t "2025010100$(printf '%02d' "$N")" "$DMG"
}
install_app() { rm -rf "$T/apps/Foo.app"; plist "$T/apps/Foo.app" "$1" "$2"; }
write_record() {   # write_record <dest>: a stale fingerprint, the app it produced
  mkdir -p "$REC"
  printf 'sha=x\nfingerprint=file|1|1\napp=Foo.app\n' > "$REC/${1//\//__}"
}
fetch() {   # fetch <dest> [--live]
  local dry=--dry-run
  [ "${2:-}" = --live ] && dry=""
  : > "$CALLS"; : > "$SHAS"
  PATH="$T/bin:$PATH" HOME="$T/home" APPS_ROOT="$T/apps" TMPDIR="$T/tmp" \
    bash "$FI" $dry --no-manual --host ScratchHost --only "$1" "$T/manifest.json" "$T/cache" 2>&1
}
attaches() { grep -c '^attach$' "$CALLS" 2>/dev/null || true; }
hashes()   { wc -l < "$SHAS" 2>/dev/null | tr -d ' '; }

write_record ScratchHost/Foo.dmg

echo "================ 1. dmg newer than the installed app: installs"
install_app 1.0 100; make_dmg 2.0 200
out="$(fetch ScratchHost/Foo.dmg)"
says   "names both versions"           "$out" "dmg 2.0 (200) is newer than installed 1.0 (100)"
says   "and would copy it"             "$out" "[dry-run] would copy it"
saysnt "never claims current"          "$out" "installed and current"
says   "the dmg was mounted once"      "$(attaches)" "1"

echo "================ 2. same version, new mtime: does NOT install"
install_app 2.0 200; make_dmg 2.0 200
touch -t 202601010000 "$DMG"
out="$(fetch ScratchHost/Foo.dmg)"
says   "reads as current"              "$out" "installed and current (dmg 2.0 (200) not newer than installed 2.0 (200))"
saysnt "nothing copied"                "$out" "would copy"

echo "================ 3. the same file again: answered from the cache, no mount"
out="$(fetch ScratchHost/Foo.dmg)"
says   "still current"                 "$out" "not newer than installed 2.0"
says   "hdiutil never ran"             "$(attaches)" "0"
cache="$T/cache/.stamps/ScratchHost__Foo.dmg.dmgver"
says   "cache holds fp, app, versions" "$(cat "$cache" 2>/dev/null)" "$(printf 'file|%s\tFoo.app\t2.0\t200' "$(/usr/bin/stat -f '%z|%m' "$DMG")")"

echo "================ 4. a touch invalidates the cache (fingerprint-keyed)"
touch -t 202602020000 "$DMG"
out="$(fetch ScratchHost/Foo.dmg)"
says   "re-read, still current"        "$out" "not newer than installed 2.0"
says   "mounted again once"            "$(attaches)" "1"

echo "================ 5. dmg OLDER than the installed app: does NOT install"
install_app 3.1 310; make_dmg 3.0.9 309
out="$(fetch ScratchHost/Foo.dmg)"
says   "reads as current"              "$out" "installed and current (dmg 3.0.9 (309) not newer than installed 3.1 (310))"
saysnt "nothing copied"                "$out" "would copy"

echo "================ 6. sort -V, not string order: 3.10 is newer than 3.9"
install_app 3.9 1; make_dmg 3.10 1
out="$(fetch ScratchHost/Foo.dmg)"
says   "newer by version order"        "$out" "dmg 3.10 (1) is newer than installed 3.9 (1)"

echo "================ 7. equal short version, higher CFBundleVersion: installs"
install_app 4.0 400; make_dmg 4.0 401
out="$(fetch ScratchHost/Foo.dmg)"
says   "the build decides"             "$out" "dmg 4.0 (401) is newer than installed 4.0 (400)"
says   "and would copy it"             "$out" "[dry-run] would copy it"

echo "================ 7a. app in a subfolder beside an Applications alias"
# The alias must not be followed: it leads to the installed 1.0.
install_app 1.0 100; LAYOUT=vendor make_dmg 2.0 200
out="$(fetch ScratchHost/Foo.dmg)"
says   "reads the dmg's own app"       "$out" "dmg 2.0 (200) is newer than installed 1.0 (100)"
says   "and would copy it"             "$out" "[dry-run] would copy it"

echo "================ 7b. a beta replaced by its release: sort -V disagrees"
# sort -V ranks 1.0-beta above 1.0; the build says newer, so neither is
# trusted and the fingerprint decides (it installs, as before).
install_app 1.0-beta 99; make_dmg 1.0 100
out="$(fetch ScratchHost/Foo.dmg)"
says   "says they disagree"            "$out" "versions disagree"
says   "and would copy it"             "$out" "[dry-run] would copy it"
saysnt "never claims current"          "$out" "installed and current"

echo "================ 7c. a calendar-versioned app: 2024.1 installed, 24.2 in the dmg"
install_app 2024.1 5; make_dmg 24.2 6
out="$(fetch ScratchHost/Foo.dmg)"
says   "would copy"                    "$out" "[dry-run] would copy it"
saysnt "never claims current"          "$out" "installed and current"

echo "================ 7d. same short version, no CFBundleVersion either side"
# One comparison cannot confirm "not newer", so the fingerprint decides.
install_app 5.0 -; make_dmg 5.0 -
out="$(fetch ScratchHost/Foo.dmg)"
says   "would copy"                    "$out" "[dry-run] would copy it"
saysnt "never claims current"          "$out" "installed and current"

echo "================ 8. app not installed: installs as today, no mount"
rm -rf "$T/apps/Foo.app"; make_dmg 4.0 400
out="$(fetch ScratchHost/Foo.dmg)"
says   "would copy"                    "$out" "[dry-run] would copy it"
saysnt "no version talk"               "$out" "not newer"
says   "hdiutil never ran"             "$(attaches)" "0"

echo "================ 9. dmg app without version keys: fingerprint fallback"
install_app 4.0 400; make_dmg - -
out="$(fetch ScratchHost/Foo.dmg)"
says   "says it could not read"        "$out" "version unreadable"
says   "and falls back to copying"     "$out" "[dry-run] would copy it"

echo "================ 10. a .dmg that will not attach: fingerprint fallback"
head -c 4096 /dev/urandom > "$DMG"
out="$(fetch ScratchHost/Foo.dmg)"
says   "says it could not read"        "$out" "version unreadable"
says   "and falls back to copying"     "$out" "[dry-run] would copy it"

echo "================ 11. an attach that hangs is bounded"
make_dmg 4.0 400
start=$(date +%s)
out="$(HDIUTIL_HANG=1 DMG_ATTACH_SECS=2 fetch ScratchHost/Foo.dmg)"
took=$(( $(date +%s) - start ))
says   "falls back"                    "$out" "version unreadable"
[ "$took" -lt 20 ] && ok "returned in ${took}s, not the 60 s hang" || bad "took ${took}s"

echo "================ 12. no record: 'produces' names the app"
rm -f "$REC/ScratchHost__Foo.dmg"
install_app 4.0 400; make_dmg 4.0 400
out="$(fetch ScratchHost/Foo.dmg)"
says   "reads as current"              "$out" "not newer than installed 4.0"

echo "================ 13. no record and no 'produces': today's behaviour"
cp "$DMG" "$T/src/Bare.dmg"
out="$(fetch ScratchHost/Bare.dmg)"
says   "would copy"                    "$out" "[dry-run] would copy it"
says   "hdiutil never ran"             "$(attaches)" "0"

echo "================ 14. sha256 pin still gates, before any mount"
out="$(fetch ScratchHost/Pinned.dmg --live)"
says   "rejected"                      "$out" "sha256 mismatch"
says   "hdiutil never ran"             "$(attaches)" "0"
rm -f "$T/cache/.stamps/ScratchHost__Pinned.dmg.dmgver"
out="$(fetch ScratchHost/Pinned.dmg)"
saysnt "a dry run hashes nothing"      "$out" "sha256 mismatch"
says   "no hash in a dry run"          "$(hashes)" "0"

echo "================ 14a. a newer pinned dmg is hashed once, not twice"
install_app 1.0 100; FILL=1 make_dmg 2.0 200
sum=$(/usr/bin/shasum -a 256 "$DMG" | awk '{print $1}')
jq --arg s "$sum" --arg p "$DMG" '.apps["ScratchHost/Good.dmg"] = {path: $p, produces: ["Foo.app"], sha256: $s}' \
  "$T/manifest.json" > "$T/m.tmp" && mv "$T/m.tmp" "$T/manifest.json"
out="$(fetch ScratchHost/Good.dmg --live)"
says   "newer"                         "$out" "dmg 2.0 (200) is newer than installed 1.0 (100)"
[ -f "$T/cache/ScratchHost/Good.dmg" ] && ok "installer staged" || bad "nothing staged: $out"
says   "one hash"                      "$(hashes)" "1"

echo "================ 15. a pkg file entry is not version-gated"
head -c 4096 /dev/urandom > "$T/src/Tool.pkg"
out="$(fetch ScratchHost/Tool.pkg)"
says   "would copy as before"          "$out" "[dry-run] would copy it"
saysnt "no version talk"               "$out" "not newer"
says   "hdiutil never ran"             "$(attaches)" "0"

echo "================ 16. a live (non-dry) run of a same-version dmg copies nothing"
write_record ScratchHost/Foo.dmg
install_app 4.0 400; make_dmg 4.0 400
out="$(fetch ScratchHost/Foo.dmg --live)"
says   "reads as current"              "$out" "not newer than installed 4.0"
[ ! -e "$T/cache/ScratchHost/Foo.dmg" ] && ok "no installer staged" || bad "a copy was staged"
[ ! -e "$T/cache/.stamps/ScratchHost__Foo.dmg" ] && ok "no stamp written" || bad "a stamp was written"

echo "================ 17. nothing left mounted or behind in TMPDIR"
if mount | grep -F -q "$T"; then bad "a scratch dmg is still mounted"; else ok "no mounts left"; fi
left=$(find "$T/tmp" -mindepth 1 -maxdepth 1 | wc -l | tr -d ' ')
[ "$left" -eq 0 ] && ok "TMPDIR empty" || bad "TMPDIR holds $left entries: $(ls "$T/tmp")"

printf '\n%d passed, %d failed\n' "$PASS" "$FAIL"
[ "$FAIL" -eq 0 ]
