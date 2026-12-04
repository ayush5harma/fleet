#!/usr/bin/env bash
# fetch-installers' ORDERED version decision for a downloaded app, offline.
#
# WHY (2026-12-03). A URL entry had two up-to-date tests: the upstream
# fingerprint equal to the install record's, and `installed_build_in_url`,
# the installed version appearing in the resolved URL. Neither is an order.
# So an app its own updater had taken PAST the vendor's link was downloaded
# and the older release handed to install-apps (the only shelter was
# `present_is_current`, which stops a switch updating the app at all), and
# an installed "10.1" read as current against a link naming 10.1.5, because
# "10.1" is in that string. Found in review on 2026-12-02, when Progressive
# Downloader was briefly made a managed entry and had to be reverted.
#
# The rule these cases pin: a version matches a URL only as a WHOLE dotted
# number, and a downloaded dmg replaces an installed app only when the bundle
# inside it is strictly newer (the gate a `file` dmg has had since
# 2026-09-26, test/installer-file-version). Doubt installs, as before.
#
# Everything is scratch: an exported `curl` function answers the HEAD from a
# canned header block and the download by copying a scratch dmg, `aria2c` is
# a function that fails so the curl path is the one taken, `hdiutil` is a
# logging wrapper, and HOME, APPS_ROOT and TMPDIR sit under one mktemp root.
# No network, no /Applications, no root, nothing installed.
set -u
W="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
FI="$W/scripts/fetch-installers.sh"
T="$(mktemp -d)"
cleanup() {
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
is()    { [ "$2" = "$3" ] && ok "$1" || bad "$1 -- want '$3', got '$2'"; }

mkdir -p "$T/bin" "$T/home" "$T/apps" "$T/cache" "$T/src" "$T/tmp"
REC="$T/home/.local/state/nix-app-installer/installed"
DMG="$T/src/Foo.dmg"
CALLS="$T/hdiutil.calls"
GETS="$T/curl.gets"
HEAD="$T/head"
{
  printf '#!/bin/bash\n'
  printf 'printf "%%s\\n" "$1" >> "%s"\n' "$CALLS"
  printf 'exec /usr/bin/hdiutil "$@"\n'
} > "$T/bin/hdiutil"
chmod +x "$T/bin/hdiutil"

# HEAD: the canned block in $HEAD (absent = the request fails, so there is no
# fingerprint). GET: `-o <file>` receives the scratch dmg, and is counted.
curl() {
  local out="" prev="" a head=0
  for a in "$@"; do
    case "$a" in --version) echo "curl 8.0.0 (stub)"; return 0 ;; -fsSIL) head=1 ;; esac
    [ "$prev" = -o ] && out="$a"
    prev="$a"
  done
  if [ "$head" -eq 1 ]; then
    [ -f "$HEAD" ] || return 22
    cat "$HEAD"; return 0
  fi
  [ -n "$out" ] || return 2
  printf 'x\n' >> "$GETS"
  /bin/cp "$DMG" "$out"
}
aria2c() { return 1; }
export T DMG HEAD GETS
export -f curl aria2c

PLAIN="https://downloads.example.invalid/Foo.dmg"
cat > "$T/manifest.json" <<JSON
{
  "apps": {
    "ScratchHost/Foo.dmg":   { "produces": [ "Foo.app" ], "resolver": "direct", "url": "$PLAIN" },
    "ScratchHost/Patch.dmg": { "produces": [ "Foo.app" ], "resolver": "direct",
                               "url": "https://downloads.example.invalid/update/10.1.5/Foo_10_1_5.dmg" },
    "ScratchHost/Exact.dmg": { "produces": [ "Foo.app" ], "resolver": "direct",
                               "url": "https://downloads.example.invalid/update/10.1/Foo_10_1.dmg" },
    "ScratchHost/Twice.dmg": { "produces": [ "Foo.app" ], "resolver": "direct",
                               "url": "https://downloads.example.invalid/10.1.5/x/10.1/Foo.dmg" },
    "ScratchHost/Tail.dmg":  { "produces": [ "Foo.app" ], "resolver": "direct",
                               "url": "https://downloads.example.invalid/Foo-16.113.26091740.dmg" }
  }
}
JSON

plist() {   # plist <app-dir> <short|-> <build|->
  mkdir -p "$1/Contents"
  rm -f "$1/Contents/Info.plist"
  /usr/libexec/PlistBuddy -c 'Add :CFBundleName string Foo' "$1/Contents/Info.plist" >/dev/null
  [ "$2" = - ] || /usr/libexec/PlistBuddy -c "Add :CFBundleShortVersionString string $2" "$1/Contents/Info.plist"
  [ "$3" = - ] || /usr/libexec/PlistBuddy -c "Add :CFBundleVersion string $3" "$1/Contents/Info.plist"
}
# Padded past verify_download's 1 MB floor and converted to UDIF, which its
# `hdiutil imageinfo` accepts (a raw hybrid image fails it). NAME=Other.app
# builds an image whose bundle is not the one the entry produces.
N=0
make_dmg() {   # make_dmg <short|-> <build|->: also a new upstream fingerprint
  rm -rf "$T/stage" "$DMG" "$T/raw.dmg"
  plist "$T/stage/${NAME:-Foo.app}" "$1" "$2"
  head -c 2000000 /dev/urandom > "$T/stage/filler"
  /usr/bin/hdiutil makehybrid -quiet -hfs -hfs-volume-name Foo -o "$T/raw.dmg" "$T/stage"
  /usr/bin/hdiutil convert -quiet "$T/raw.dmg" -format UDRO -o "$DMG"
  N=$((N + 1))
  serve "$N"
}
serve() {   # serve <n>: the HEAD names revision n of the upstream file
  {
    printf 'HTTP/2 200 \r\n'
    printf 'content-length: %s\r\n' "$((2000000 + $1))"
    printf 'last-modified: Tue, %02d Dec 2026 10:00:00 GMT\r\n' "$1"
    printf '\r\n'
    printf 'x-sc-url-effective: %s\n' "$PLAIN"
  } > "$HEAD"
}
install_app() { rm -rf "$T/apps/Foo.app"; plist "$T/apps/Foo.app" "$1" "$2"; }
write_record() {   # write_record <dest>: a stale fingerprint, the app it produced
  mkdir -p "$REC"
  printf 'sha=x\nfingerprint=stale|1|1|\napp=Foo.app\n' > "$REC/${1//\//__}"
}
fetch() {   # fetch <dest> [--dry]
  local dry=""
  [ "${2:-}" = --dry ] && dry=--dry-run
  : > "$CALLS"; : > "$GETS"
  PATH="$T/bin:$PATH" HOME="$T/home" APPS_ROOT="$T/apps" TMPDIR="$T/tmp" \
    bash "$FI" $dry --no-manual --host ScratchHost --only "$1" "$T/manifest.json" "$T/cache" 2>&1
}
attaches() { grep -c '^attach$' "$CALLS" 2>/dev/null || true; }
gets()     { wc -l < "$GETS" 2>/dev/null | tr -d ' '; }
staged()   { [ -f "$T/cache/ScratchHost/Foo.dmg" ] && echo yes || echo no; }
unstage()  { rm -f "$T/cache/ScratchHost/Foo.dmg" "$T/cache/.stamps/ScratchHost__Foo.dmg"; }
STAMP="$T/cache/.stamps/ScratchHost__Foo.dmg"

echo "================ A. a version matches a URL only as a whole dotted number"
make_dmg 1.0 1
for d in Patch Exact Tail Twice; do write_record "ScratchHost/$d.dmg"; done

echo "---- 1. installed 10.1, the link names 10.1.5: behind, never 'current'"
install_app 10.1 10.1.14160
out="$(fetch ScratchHost/Patch.dmg --dry)"
says   "it would download"            "$out" "would download"
saysnt "and never claims current"     "$out" "installed and current"

echo "---- 2. installed 10.1, the link names 10.1: current, nothing fetched"
out="$(fetch ScratchHost/Exact.dmg --dry)"
says   "it reads as current"          "$out" "installed and current (the installed build is the one upstream names"
saysnt "nothing would be downloaded"  "$out" "would download"

echo "---- 3. a version that is the TAIL of the link's number is not that number"
install_app 6.113.26091740 6.113.26091740
out="$(fetch ScratchHost/Tail.dmg --dry)"
says   "it would download"            "$out" "would download"
saysnt "and never claims current"     "$out" "installed and current"

echo "---- 4. the whole number, between a hyphen and the extension, still matches"
install_app 16.113 16.113.26091740
out="$(fetch ScratchHost/Tail.dmg --dry)"
says   "it reads as current"          "$out" "installed and current (the installed build is the one upstream names"

echo "---- 4a. a rejected occurrence does not end the search: the next one counts"
# 10.1 inside 10.1.5 is not a match, the later /10.1/ is. Pins the loop: with
# only the first occurrence tested this entry would download on every switch.
install_app 10.1 10.1.14160
out="$(fetch ScratchHost/Twice.dmg --dry)"
says   "it reads as current"          "$out" "installed and current (the installed build is the one upstream names"

echo "================ B. a downloaded dmg replaces an app only when it is newer"
write_record ScratchHost/Foo.dmg

echo "---- 5. upstream is OLDER than the installed app: downloaded, never staged"
install_app 2.0 200; make_dmg 1.0 100
out="$(fetch ScratchHost/Foo.dmg)"
says   "names both versions"          "$out" "installed and current (dmg 1.0 (100) not newer than installed 2.0 (200))"
is     "one download"                 "$(gets)" "1"
is     "one mount"                    "$(attaches)" "1"
is     "no installer staged"          "$(staged)" "no"
[ ! -e "$STAMP" ] && ok "no stamp written" || bad "a stamp was written"
saysnt "nothing reported as updated"  "$out" "updated ->"

echo "---- 6. the same upstream again: answered from the cache, no download"
out="$(fetch ScratchHost/Foo.dmg)"
says   "still current"                "$out" "not newer than installed 2.0"
is     "no download"                  "$(gets)" "0"
is     "no mount"                     "$(attaches)" "0"

echo "---- 7. ...and a dry run says the same, not 'would download'"
out="$(fetch ScratchHost/Foo.dmg --dry)"
says   "current"                      "$out" "not newer than installed 2.0"
saysnt "no download announced"        "$out" "would download"

echo "---- 8. upstream is the SAME version under a new fingerprint: not staged"
make_dmg 2.0 200
out="$(fetch ScratchHost/Foo.dmg)"
says   "reads as current"             "$out" "installed and current (dmg 2.0 (200) not newer than installed 2.0 (200))"
is     "one download"                 "$(gets)" "1"
is     "no installer staged"          "$(staged)" "no"

echo "---- 9. upstream is NEWER: staged and stamped"
make_dmg 3.0 300
out="$(fetch ScratchHost/Foo.dmg)"
says   "names both versions"          "$out" "dmg 3.0 (300) is newer than installed 2.0 (200)"
says   "and stages it"                "$out" "updated ->"
is     "installer staged"             "$(staged)" "yes"
[ -s "$STAMP" ] && ok "stamp written" || bad "no stamp"
saysnt "never claims current"         "$out" "installed and current"

echo "---- 9a. staged and awaiting install, then the app updates itself past it"
# install-apps installs whatever is staged, so the copy must go: left there,
# the next switch would put 3.0 over 3.1.
install_app 3.1 310
out="$(fetch ScratchHost/Foo.dmg --dry)"
says   "a dry run only reports"       "$out" "would discard the staged installer"
is     "and keeps the file"           "$(staged)" "yes"
out="$(fetch ScratchHost/Foo.dmg)"
says   "reads as current"             "$out" "installed and current (dmg 3.0 (300) not newer than installed 3.1 (310))"
says   "says it discarded the copy"   "$out" "discarded the staged installer"
is     "no installer staged"          "$(staged)" "no"
[ ! -e "$STAMP" ] && ok "stamp removed" || bad "the stamp is still there"
is     "no download"                  "$(gets)" "0"

echo "---- 9b. staged for a NEWER release: still awaiting install, untouched"
install_app 2.0 200; make_dmg 3.0 300
out="$(fetch ScratchHost/Foo.dmg)"
is     "installer staged"             "$(staged)" "yes"
out="$(fetch ScratchHost/Foo.dmg)"
says   "awaiting install"             "$out" "downloaded, awaiting install"
is     "still staged"                 "$(staged)" "yes"
is     "no download"                  "$(gets)" "0"

echo "---- 9c. a staged copy from an OLDER upstream goes when the new one is not newer"
install_app 3.5 350; make_dmg 3.2 320
out="$(fetch ScratchHost/Foo.dmg)"
says   "reads as current"             "$out" "not newer than installed 3.5"
says   "says it discarded the copy"   "$out" "discarded the staged installer"
is     "no installer staged"          "$(staged)" "no"

echo "---- 9d. no build number in the download: doubt installs, even an older short version"
# 24.2 against 2024.1 is why a short version alone is not trusted as "older".
unstage; install_app 2.0 200; make_dmg 1.0 -
out="$(fetch ScratchHost/Foo.dmg)"
says   "says it is inconclusive"      "$out" "version compare inconclusive"
is     "installer staged"             "$(staged)" "yes"

echo "---- 10. 3.10 is newer than 3.9 (order, not string order)"
unstage; install_app 3.9 1; make_dmg 3.10 1
out="$(fetch ScratchHost/Foo.dmg)"
says   "newer by version order"       "$out" "dmg 3.10 (1) is newer than installed 3.9 (1)"
is     "installer staged"             "$(staged)" "yes"

echo "---- 11. the app is not installed: fetched as before, never mounted"
unstage; rm -rf "$T/apps/Foo.app"; make_dmg 1.0 100
out="$(fetch ScratchHost/Foo.dmg)"
is     "installer staged"             "$(staged)" "yes"
is     "no mount"                     "$(attaches)" "0"
saysnt "no version talk"              "$out" "not newer"

echo "---- 12. the image holds some other bundle: doubt installs, as before"
unstage; install_app 2.0 200; NAME=Other.app make_dmg 1.0 100
out="$(fetch ScratchHost/Foo.dmg)"
says   "says it could not read"       "$out" "version unreadable"
is     "installer staged"             "$(staged)" "yes"

echo "---- 13. short and build disagree: doubt installs, as before"
unstage; install_app 1.0-beta 99; make_dmg 1.0 100
out="$(fetch ScratchHost/Foo.dmg)"
says   "says they disagree"           "$out" "versions disagree"
is     "installer staged"             "$(staged)" "yes"

echo "---- 14. no record at all: 'produces' names the app, and it is not downgraded"
unstage; rm -f "$REC/ScratchHost__Foo.dmg"
install_app 2.0 200; make_dmg 1.0 100
out="$(fetch ScratchHost/Foo.dmg)"
says   "reads as current"             "$out" "not newer than installed 2.0"
is     "no installer staged"          "$(staged)" "no"

echo "---- 15. no fingerprint (the HEAD failed): still gated, nothing cached"
write_record ScratchHost/Foo.dmg
install_app 2.0 200; make_dmg 1.0 100; rm -f "$HEAD"
rm -f "$T/cache/.stamps/ScratchHost__Foo.dmg.dmgver"
out="$(fetch ScratchHost/Foo.dmg)"
says   "reads as current"             "$out" "not newer than installed 2.0"
is     "no installer staged"          "$(staged)" "no"
[ ! -e "$T/cache/.stamps/ScratchHost__Foo.dmg.dmgver" ] && ok "no probe cached without a fingerprint" \
  || bad "a probe was cached under an empty fingerprint"

echo "---- 16. the fingerprint match still answers first, with no download"
install_app 2.0 200; make_dmg 1.0 100
fp="$PLAIN|Tue, $(printf '%02d' "$N") Dec 2026 10:00:00 GMT|$((2000000 + N))|"
printf 'sha=x\nfingerprint=%s\napp=Foo.app\n' "$fp" > "$REC/ScratchHost__Foo.dmg"
out="$(fetch ScratchHost/Foo.dmg)"
says   "upstream unchanged"           "$out" "installed and current (upstream unchanged)"
is     "no download"                  "$(gets)" "0"

echo "================ C. nothing left behind"
if mount | grep -F -q "$T"; then bad "a scratch dmg is still mounted"; else ok "no mounts left"; fi
left=$(find "$T/tmp" -mindepth 1 -maxdepth 1 | wc -l | tr -d ' ')
[ "$left" -eq 0 ] && ok "TMPDIR empty" || bad "TMPDIR holds $left entries: $(ls "$T/tmp")"
left=$(find "$T/cache" -name '.fetch-*' | wc -l | tr -d ' ')
[ "$left" -eq 0 ] && ok "no download temp left in the cache" || bad "$left download temp file(s) left in the cache"

printf '\n%d passed, %d failed\n' "$PASS" "$FAIL"
[ "$FAIL" -eq 0 ]
