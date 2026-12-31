#!/usr/bin/env bash
# The drag-install's replace step (scripts/install-apps.sh: copy_apps,
# staged_bundle_ok, swap_into_place, sweep_staging_leftovers) against a scratch
# APPS_ROOT, plus one whole install-apps run for the "produces" rule -- the
# PR #213 review M2/M3/M4 cases:
#
#   a clean swap; a failed copy, a staged copy with the wrong bundle id and a
#   failed rename each leave the old bundle in place and report "found but
#   not installed" (2), never "nothing here"; a zip whose copy fails is
#   copied once, not again a level down; a lost restore leaves the .old
#   whole and the next run's sweep puts it back; the sweep removes only a
#   dead, older run's exact leftovers; a declared bundle missing after the
#   install fails the run (exit 1) and keeps the installer cached; a signed
#   bundle whose files carry Finder info (Google Chrome's own image) is
#   installed with that removed, while a resource fork or a changed sealed
#   file is still refused -- that case alone runs the real authenticity gate,
#   against the real codesign.
#
# No root, no /Applications, no network: APPS_ROOT, HOME and the cache are
# under mktemp -d, and the functions are sourced from the script one by one
# (the whole script would start a reconcile when loaded).
set -u
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
IA="$ROOT/scripts/install-apps.sh"
T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT
pass=0; fail=0
ok()  { pass=$((pass + 1)); printf '  PASS  %s\n' "$1"; }
bad() { fail=$((fail + 1)); printf '  FAIL  %s\n' "$1"; }
is()  { if [ "$2" = "$3" ]; then ok "$1"; else bad "$1 (want '$3', got '$2')"; fi; }
says(){ case "$2" in *"$3"*) ok "$1" ;; *) bad "$1 -- no '$3' in: $2" ;; esac; }
saysnt(){ case "$2" in *"$3"*) bad "$1 -- '$3' is in: $2" ;; *) ok "$1" ;; esac; }

# One function at a time, through a file: bash 3.2 cannot source <(...).
# shellcheck disable=SC1090  # the file is written on the line before
fn() { awk -v f="$1" '$0 ~ "^"f"\\(\\) \\{" {p=1} p{print} /^\}/{if(p)exit}' "$IA" >"$T/fn.$1.sh"; . "$T/fn.$1.sh"; }
for f in bounded_capture seal_check copy_apps staged_bundle_ok swap_into_place sweep_staging_leftovers install_zip; do fn "$f"; done
manifest_field() { echo ""; }   # no "run" entry: install_zip copies
# The authenticity gate copy_apps calls first is test/installer-trust's
# subject; here every bundle passes it, so these cases see only the copy
# (case 9 puts the real one back).
trust_app_gate() { return 0; }
trust_app_strip_sideband() { return 0; }
# shellcheck disable=SC2034  # read by the sourced install_zip / copy_apps
CURRENT_DEST=common/Foo.zip STAGED_VERIFIED=0

A="$T/apps"
mkapp() {   # mkapp <dir> <name> <version> [bundle id]
  mkdir -p "$1/$2.app/Contents/MacOS"
  cat >"$1/$2.app/Contents/Info.plist" <<PL
<?xml version="1.0" encoding="UTF-8"?>
<plist version="1.0"><dict>
<key>CFBundleIdentifier</key><string>${4:-test.$2}</string>
<key>CFBundleShortVersionString</key><string>$3</string>
<key>CFBundleExecutable</key><string>$2</string>
</dict></plist>
PL
  printf '#!/bin/sh\n' >"$1/$2.app/Contents/MacOS/$2"; chmod +x "$1/$2.app/Contents/MacOS/$2"
}
ver() { /usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' "$1/Contents/Info.plist" 2>/dev/null; }
leftovers() { find "$A" -maxdepth 1 -name '.*.app.*' | wc -l | tr -d ' '; }
reset() { rm -rf "$A" "$T/src"; mkdir -p "$A" "$T/src"; mkapp "$A" Foo 1.0; mkapp "$T/src" Foo 2.0; }
export APPS_ROOT="$A"; APPS_ROOT="$A"

echo "================ 1. a clean swap ========================================"
reset
out="$(copy_apps "$T/src" 1 2>&1)"; rc=$?
is   "rc 0"                              "$rc" "0"
says "it says it refreshes"              "$out" "Already in $A: Foo.app — refreshing"
is   "the new version is in place"       "$(ver "$A/Foo.app")" "2.0"
is   "no staging or .old left"           "$(leftovers)" "0"

echo "================ 2. the copy fails: old kept, 'found but not installed' ="
reset
cp() { return 1; }
out="$(copy_apps "$T/src" 1 2>&1)"; rc=$?
unset -f cp
is   "rc 2, not 1"                       "$rc" "2"
says "it says so"                        "$out" "ERROR: could not install Foo.app; the previous copy (if any) is untouched"
is   "the old version is untouched"      "$(ver "$A/Foo.app")" "1.0"
is   "no staging left"                   "$(leftovers)" "0"

echo "================ 3. a staged copy of another app is refused =============="
reset
cp() { local last="${*: -1}"; command cp "$@" && /usr/libexec/PlistBuddy -c 'Set :CFBundleIdentifier evil.other' "$last/Contents/Info.plist"; }
out="$(copy_apps "$T/src" 1 2>&1)"; rc=$?
unset -f cp
is   "rc 2"                              "$rc" "2"
says "it names the mismatch"             "$out" "has CFBundleIdentifier 'evil.other', expected 'test.Foo'"
is   "the old version is untouched"      "$(ver "$A/Foo.app")" "1.0"
is   "no staging left"                   "$(leftovers)" "0"

echo "================ 4. the second rename fails: the old one goes back ======="
reset
mv() { case "$1" in *.incoming.*) return 1 ;; esac; command mv "$@"; }
out="$(copy_apps "$T/src" 1 2>&1)"; rc=$?
unset -f mv
is   "rc 2"                              "$rc" "2"
says "it says so"                        "$out" "could not move Foo.app into place; the previous copy (if any) is untouched"
is   "the old version is back"           "$(ver "$A/Foo.app")" "1.0"
is   "nothing left beside it"            "$(leftovers)" "0"

echo "================ 5. the restore fails too: the .old is named, then swept back"
reset
mv() { case "$1" in *.incoming.*|*.old.*) return 1 ;; esac; command mv "$@"; }
out="$(copy_apps "$T/src" 1 2>&1)"; rc=$?
unset -f mv
is   "rc 2"                              "$rc" "2"
says "it names where the old copy is"    "$out" "the previous copy is at $A/.Foo.app.old.$$"
saysnt "and never claims it is untouched" "$out" "untouched"
[ -e "$A/Foo.app" ] && bad "the target is missing (the failure is real)" || ok "the target is missing (the failure is real)"
# The run dies here; a later run (another pid) finds the leftover.
command mv "$A/.Foo.app.old.$$" "$A/.Foo.app.old.999999"; touch -t 202001010000 "$A/.Foo.app.old.999999"
# shellcheck disable=SC2034  # read by the sourced sweep_staging_leftovers
RUN_START="$(date +%s)"
out="$(sweep_staging_leftovers 2>&1)"
says "the next run restores it"          "$out" "Restored Foo.app from an interrupted swap (.Foo.app.old.999999)"
is   "the old version is back"           "$(ver "$A/Foo.app")" "1.0"

echo "================ 6. the sweep: only a dead, older run's exact leftovers ==="
reset
mkapp "$T/x" Bar 1.0
for n in .Foo.app.incoming.999998 .Foo.app.old.999997 .Gone.app.old.999996 .Foo.app.backup .Foo.app.incoming.abc; do
  command cp -R "$T/x/Bar.app" "$A/$n"; touch -t 202001010000 "$A/$n"
done
sleep 60 & live=$!
command cp -R "$T/x/Bar.app" "$A/.Foo.app.incoming.$live"; touch -t 202001010000 "$A/.Foo.app.incoming.$live"
command cp -R "$T/x/Bar.app" "$A/.Foo.app.incoming.999995"   # mtime now: newer than this run
# shellcheck disable=SC2034  # read by the sourced sweep_staging_leftovers
RUN_START=$(( $(date +%s) - 5 ))
out="$(sweep_staging_leftovers 2>&1)"
kill "$live" 2>/dev/null; wait "$live" 2>/dev/null
[ -e "$A/.Foo.app.incoming.999998" ] && bad "a dead run's .incoming is removed" || ok "a dead run's .incoming is removed"
[ -e "$A/.Foo.app.old.999997" ] && bad "an .old whose app is present is removed" || ok "an .old whose app is present is removed"
is   "  and the app itself is untouched" "$(ver "$A/Foo.app")" "1.0"
[ -d "$A/Gone.app" ] && ok "an .old whose app is missing is moved back" || bad "an .old whose app is missing is moved back"
[ -e "$A/.Foo.app.backup" ] && ok "another name is left alone" || bad "another name is left alone"
[ -e "$A/.Foo.app.incoming.abc" ] && ok "a non-pid suffix is left alone" || bad "a non-pid suffix is left alone"
[ -e "$A/.Foo.app.incoming.$live" ] && ok "a live run's staging is left alone" || bad "a live run's staging is left alone"
[ -e "$A/.Foo.app.incoming.999995" ] && ok "one newer than this run is left alone" || bad "one newer than this run is left alone"
says "it says what it removed"           "$out" "Removed a leftover from an interrupted install: .Foo.app.incoming.999998"

echo "================ 7. a zip whose copy fails is copied once, no second level"
reset
(cd "$T/src" && /usr/bin/ditto -c -k --keepParent Foo.app "$T/Foo.zip")
cp() { echo "cp-called" >>"$T/cp.calls"; return 1; }
: >"$T/cp.calls"
out="$(install_zip "$T/Foo.zip" 2>&1)"; rc=$?
unset -f cp
is   "rc 1"                              "$rc" "1"
is   "one copy attempt"                  "$(grep -c cp-called "$T/cp.calls")" "1"
saysnt "not 'no .app found'"             "$out" "no .app found"
is   "the old version is untouched"      "$(ver "$A/Foo.app")" "1.0"

echo "================ 8. a whole run: a missing 'produces' bundle fails it ====="
rm -rf "$A"; mkdir -p "$A" "$T/home" "$T/cache/common"
mkapp "$T/zsrc" Foo 3.0
(cd "$T/zsrc" && /usr/bin/ditto -c -k --keepParent Foo.app "$T/cache/common/Foo.zip")
# Pinned by its sha256: an entry with neither a team nor a hash is refused
# before it reaches the copy this case is about.
zsha=$(shasum -a 256 "$T/cache/common/Foo.zip" | awk '{print $1}')
cat >"$T/manifest.json" <<J
{ "apps": { "common/Foo.zip": { "produces": ["Foo.app", "Missing.app"], "sha256": "$zsha" } },
  "unmanaged": { "common": { "leave": [] }, "ScratchHost": { "mode": "report", "leave": [] } } }
J
out="$(HOME="$T/home" APPS_ROOT="$A" bash "$IA" --no-uninstall --manifest "$T/manifest.json" --host ScratchHost "$T/cache" 2>&1)"; rc=$?
is   "exit 1"                            "$rc" "1"
says "it names the missing bundle"       "$out" "declared bundle not found after install: $A/Missing.app"
says "it keeps the installer"            "$out" "installer remains cached for a later run"
[ -f "$T/cache/common/Foo.zip" ] && ok "the zip is still cached" || bad "the zip is still cached"
is   "the bundle it did ship is in place" "$(ver "$A/Foo.app")" "3.0"
says "the summary counts the failure"    "$out" "1 failed"

echo "================ 9. Finder info on a signed bundle: installed, the copy clean"
# The real gate and the real codesign, on bundles signed ad hoc here. An ad
# hoc signature cannot name a Developer ID team, so the wrapper drops the
# requirement and answers the team question itself; Gatekeeper is a stub.
# What is under test is what --strict objects to and what the copy keeps.
TL="$ROOT/scripts/lib/installer-trust.sh"
# shellcheck disable=SC1090  # the file is written on the same line
fnt() { awk -v f="$1" '$0 ~ "^"f"\\(\\) \\{" {p=1} p{print} /^\}/{if(p)exit}' "$TL" >"$T/fnt.$1.sh"; . "$T/fnt.$1.sh"; }
unset -f trust_app_gate trust_app_strip_sideband
for f in _trust_run trust_app_ok trust_app_gate trust_app_strip_sideband; do fnt "$f"; done
mkdir -p "$T/bin"
cat >"$T/bin/codesign" <<'EOF'
#!/bin/sh
if [ "$1" = -dv ]; then echo "TeamIdentifier=ABCDE12345" >&2; exit 0; fi
n=$#; i=0
while [ "$i" -lt "$n" ]; do
  a=$1; shift; i=$((i + 1))
  case "$a" in -R=*) ;; *) set -- "$@" "$a" ;; esac
done
exec /usr/bin/codesign "$@"
EOF
printf '#!/bin/sh\necho "$5: accepted"\n' >"$T/bin/spctl"
chmod +x "$T/bin/codesign" "$T/bin/spctl"
# shellcheck disable=SC2034  # read by the sourced trust functions
IT_CODESIGN="$T/bin/codesign" IT_SPCTL="$T/bin/spctl" IT_XATTR=/usr/bin/xattr CURRENT_TEAM=ABCDE12345 CURRENT_PINNED=0 TRUST_SIDEBAND=0
FINFO="00 00 00 00 00 00 00 00 00 00 FF FF FF FF 00 00 00 00 00 00 00 00 00 00 00 00 00 00 00 00 00 00"
mksigned() {   # mksigned <dir> <name> <version>: a Mach-O bundle, signed ad hoc
  mkapp "$1" "$2" "$3"; mkdir -p "$1/$2.app/Contents/Resources"
  command cp /usr/bin/true "$1/$2.app/Contents/MacOS/$2"
  echo data >"$1/$2.app/Contents/Resources/r.txt"
  /usr/bin/codesign -s - --force "$1/$2.app" >/dev/null 2>&1
}
finfo() { find "$1" -xattrname com.apple.FinderInfo | wc -l | tr -d ' '; }
strict() { /usr/bin/codesign --verify --deep --strict "$1" >/dev/null 2>&1; echo $?; }
sreset() { rm -rf "$A" "$T/src"; mkdir -p "$A" "$T/src"; mkapp "$A" Foo 1.0; mksigned "$T/src" Foo 2.0; }

sreset
out="$(copy_apps "$T/src" 1 2>&1)"; rc=$?
is   "a clean signed bundle: rc 0"       "$rc" "0"
saysnt "  with nothing said about Finder info" "$out" "outside its signature"
is   "  the new version is in place"     "$(ver "$A/Foo.app")" "2.0"

sreset
find "$T/src/Foo.app" -exec /usr/bin/xattr -wx com.apple.FinderInfo "$FINFO" {} +
is   "Finder info on every file: the source fails the strict check" "$(strict "$T/src/Foo.app")" "1"
out="$(copy_apps "$T/src" 1 2>&1)"; rc=$?
is   "  it is installed all the same"    "$rc" "0"
says "  it says what it found"           "$out" "carries data outside its signature"
is   "  the new version is in place"     "$(ver "$A/Foo.app")" "2.0"
is   "  the installed copy carries none" "$(finfo "$A/Foo.app")" "0"
is   "  and passes the strict check"     "$(strict "$A/Foo.app")" "0"
is   "  no staging or .old left"         "$(leftovers)" "0"

sreset
find "$T/src/Foo.app" -exec /usr/bin/xattr -wx com.apple.FinderInfo "$FINFO" {} +
printf x >"$T/src/Foo.app/Contents/Resources/r.txt/..namedfork/rsrc"
out="$(copy_apps "$T/src" 1 2>&1)"; rc=$?
is   "a resource fork beside it: rc 2"   "$rc" "2"
says "  it says why"                     "$out" "still carries data outside its signature"
is   "  the old version is untouched"    "$(ver "$A/Foo.app")" "1.0"
is   "  no staging left"                 "$(leftovers)" "0"

sreset
find "$T/src/Foo.app" -exec /usr/bin/xattr -wx com.apple.FinderInfo "$FINFO" {} +
echo changed >"$T/src/Foo.app/Contents/Resources/r.txt"
out="$(copy_apps "$T/src" 1 2>&1)"; rc=$?
is   "a changed sealed file: rc 2"       "$rc" "2"
says "  refused at the gate"             "$out" "is not validly signed by Developer ID team"
is   "  the old version is untouched"    "$(ver "$A/Foo.app")" "1.0"
is   "  no staging left"                 "$(leftovers)" "0"

printf '\n%d passed, %d failed\n' "$pass" "$fail"
[ "$fail" -eq 0 ]
