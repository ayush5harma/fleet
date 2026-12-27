#!/usr/bin/env bash
# A bundle identifier comes from an Info.plist inside a download the user
# controls, and install-apps.sh runs as root. Its uninstall path used the
# identifier as a path component, a find -name glob, a launchd label and a
# pkgutil argument, so "../../Documents/x" or "*" made root move the wrong
# things (security audit 7, 2026-12-12). Every use now goes through
# safe_bundle_id; a refused identifier skips the clean-up for that app with one
# WARNING and the bundle itself is still removed.
#
#   bash test/installer-bundle-id/run-all.sh
#
# The real script runs end to end against a scratch HOME and a scratch
# APPS_ROOT, as non-root, so nothing outside the scratch tree is touched.
# shellcheck disable=SC2034  # the globals set here are read by eval-ed functions
set -u
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT
PASS=0; FAIL=0
ok()  { PASS=$((PASS+1)); printf '  PASS  %s\n' "$1"; }
bad() { FAIL=$((FAIL+1)); printf '  FAIL  %s\n' "$1"; }
is()  { if [ "$2" = "$3" ]; then ok "$1"; else bad "$1 (want '$3', got '$2')"; fi; }
says(){ case "$2" in *"$3"*) ok "$1" ;; *) bad "$1 -- no '$3' in: $2" ;; esac; }
saysnt(){ case "$2" in *"$3"*) bad "$1 -- '$3' is in: $2" ;; *) ok "$1" ;; esac; }

BASH_BIN=""
for b in /run/current-system/sw/bin/bash /etc/profiles/per-user/"${USER:-$(id -un)}"/bin/bash \
         /nix/var/nix/profiles/default/bin/bash "$(command -v bash)"; do
  [ -x "$b" ] && [ "$("$b" -c 'echo ${BASH_VERSINFO[0]}')" -ge 4 ] && { BASH_BIN="$b"; break; }
done
[ -n "$BASH_BIN" ] || { echo "SKIP: needs bash 4+"; exit 77; }

A="$T/apps"; H="$T/home"

echo "== 1. the predicate"
fn() { awk -v n="$2" '$0 == n "() {" { p = 1 } p { print } p && $0 == "}" { exit }' "$1"; }
eval "$(fn "$ROOT/scripts/install-apps.sh" safe_bundle_id)"
if ! declare -F safe_bundle_id > /dev/null; then
  bad "safe_bundle_id does not exist"
else
  for good in com.example.app com.example.my-app_2 A9 a.b-c_d org.Foo.Bar-3.12; do
    safe_bundle_id "$good" && ok "accepted: $good" || bad "refused a plain id: $good"
  done
  for evil in '' '*' '../x' 'a/../b' 'a..b' '..' '.hidden' '-rf' '/abs' 'a/b' 'a b' 'a*' 'a?' 'a[b]' 'a"b' "a'b" 'a;b' 'a$b' 'a`b' 'a:b'; do
    safe_bundle_id "$evil" && bad "accepted: $(printf '%q' "$evil")" || ok "refused: $(printf '%q' "$evil")"
  done
  nl=$'com.x\n../../y'
  safe_bundle_id "$nl" && bad "accepted an id with a newline" || ok "refused an id with a newline"
fi

echo "== 2. the uninstall path, end to end"
cat > "$T/manifest.json" <<'EOF'
{ "apps": {}, "unmanaged": { "common": { "leave": [] }, "testhost": { "mode": "report", "leave": [] } } }
EOF
mkdir -p "$T/cache/common"
mkapp() {  # mkapp <name> <bundle id>
  mkdir -p "$A/$1.app/Contents"
  cat > "$A/$1.app/Contents/Info.plist" <<PL
<?xml version="1.0" encoding="UTF-8"?>
<plist version="1.0"><dict>
<key>CFBundleIdentifier</key><string>$2</string>
</dict></plist>
PL
}
# reset <bundle id>: a record for a dropped entry, its app in place, and state
# of the app's own plus bystanders that the id must not be able to reach.
reset() {
  rm -rf "$H" "$A"; mkdir -p "$A" "$H/.cache/system-config" "$H/.local/state/nix-app-installer/installed"
  printf 'sha=x\nfingerprint=y\napp=Victim.app\n' > "$H/.local/state/nix-app-installer/installed/common__Victim.dmg"
  mkapp Victim "$1"
  mkdir -p "$H/Library/Preferences" "$H/Library/Caches" "$H/Library/Application Support" "$H/Documents/victim" "$H/Library/LaunchAgents"
  : > "$H/Library/Preferences/com.bystander.tool.plist"
  : > "$H/Library/Preferences/com.example.victim.plist"
  : > "$H/Library/Preferences/com.example.victim.helper.plist"
  : > "$H/Library/LaunchAgents/com.bystander.agent.plist"
  : > "$H/Documents/victim/precious.txt"
}
run_ia() {  # run_ia [--dry-run]
  # No paths.env: a Mac that skips apps lists them there, and the warnings about it are not this suite's.
  env -u SC_APPS_SKIP SC_PATHS_ENV="$T/none.env" HOME="$H" APPS_ROOT="$A" "$BASH_BIN" "$ROOT/scripts/install-apps.sh" "$@" \
    --manifest "$T/manifest.json" --host testhost "$T/cache" 2>&1
}
trashed() { find "$H/.Trash" -mindepth 1 -maxdepth 1 2>/dev/null | wc -l | tr -d ' '; }
exists() { [ -e "$1" ] && echo yes || echo no; }

# Control: a plain id still gets the deep clean, so the checks below cannot
# pass just because the clean-up never runs.
reset com.example.victim
out="$(run_ia)"
is "control: the bundle is trashed" "$(exists "$A/Victim.app")" "no"
is "control: its own preference file is moved" "$(exists "$H/Library/Preferences/com.example.victim.plist")" "no"
is "control: its helper's preference file is moved" "$(exists "$H/Library/Preferences/com.example.victim.helper.plist")" "no"
is "control: a bystander's preference file stays" "$(exists "$H/Library/Preferences/com.bystander.tool.plist")" "yes"
saysnt "control: no warning for a plain id" "$out" "WARNING"

# A glob character: find -name "${bid}.*.plist" matched every preference file.
reset '*'
out="$(run_ia)"
is "star: the bundle is still removed" "$(exists "$A/Victim.app")" "no"
is "star: a bystander's preference file stays" "$(exists "$H/Library/Preferences/com.bystander.tool.plist")" "yes"
is "star: a launch agent stays" "$(exists "$H/Library/LaunchAgents/com.bystander.agent.plist")" "yes"
says "star: one WARNING names the app and quotes the id" "$out" "WARNING: Victim.app: bundle identifier \\* "

# A path: Caches/<id> resolved to the user's Documents folder.
reset '../../Documents/victim'
out="$(run_ia)"
is "dotdot: the bundle is still removed" "$(exists "$A/Victim.app")" "no"
is "dotdot: the folder the id points at stays" "$(exists "$H/Documents/victim/precious.txt")" "yes"
says "dotdot: one WARNING names the app" "$out" "WARNING: Victim.app: bundle identifier "
is "dotdot: exactly one warning" "$(printf '%s\n' "$out" | grep -c 'WARNING: Victim.app')" "1"

# Printed with %q: a space and a control character cannot forge a line.
reset $'bad id\n  [dry] fake line'
out="$(run_ia)"
is "newline: the id is printed quoted on one line" "$(printf '%s\n' "$out" | grep -c 'fake line')" "1"
says "newline: it is the \$'..' form" "$out" "bundle identifier \$'bad id\\n  [dry] fake line'"
is "newline: a bystander stays" "$(exists "$H/Library/Preferences/com.bystander.tool.plist")" "yes"

# A dry run reports the refusal, plans no clean-up for the id and moves nothing.
reset '../../Documents/victim'
out="$(run_ia --dry-run)"
saysnt "dry run: the id is not offered as the bundle's id" "$out" "(bundle: ../../Documents/victim)"
saysnt "dry run: no state move is planned for it" "$out" "would move"
says "dry run: the refusal is reported" "$out" "WARNING: Victim.app: bundle identifier"
says "dry run: it still says what it would trash" "$out" "[dry-run] would trash: Victim.app"
is "dry run: nothing moved" "$(trashed)" "0"

echo "== 3. the receipts uninstall_app forgets"
# pkgutil is an absolute path, so uninstall_app is lifted with its helpers
# stubbed and INSTALLER_PREFIX pointing at a recorder: what root would be asked
# to forget is exactly what the recorder sees.
eval "$(fn "$ROOT/scripts/install-apps.sh" uninstall_app)"
eval "$(fn "$ROOT/scripts/install-apps.sh" trash_refused_set)"
eval "$(grep '^trash_refused() ' "$ROOT/scripts/install-apps.sh")"
TRASH_OK=1; trash_move() { [ "$TRASH_OK" -eq 1 ] && mkdir -p "$(dirname "$2")" && mv "$1" "$2"; }
safe_app_rel() { return 0; }; app_path_unlinked() { return 0; }; switch_host_app_clear() { :; }
switch_descends_from() { return 1; }; app_processes() { :; }; cleanup_bundle_state() { :; }; ensure_sudo() { return 0; }
bundle_pkgids() { printf '%s\n' com.example.good.pkg '--all' '../x' 'com.example.*' com.apple.skip; }
printf '#!/bin/sh\necho "$*" >> "%s/forgot"\n' "$T" > "$T/rec"; chmod +x "$T/rec"
INSTALLER_PREFIX=("$T/rec"); DRY_RUN=0; APPS_ROOT="$T/apps3"; HOME_OWNER=""; UNMANAGED_UNINSTALL=0; HOME="$T/home3"
mkdir -p "$APPS_ROOT/Pkg.app/Contents" "$HOME"; : > "$T/forgot"
uninstall_app Pkg.app > "$T/u.out" 2>&1
is "only the plain receipt id reaches pkgutil --forget" "$(cat "$T/forgot")" "/usr/sbin/pkgutil --forget com.example.good.pkg"
is "each refused receipt is named in a warning" "$(grep -c 'WARNING: Pkg.app: package receipt' "$T/u.out")" "3"

echo "== 4. an app that will not go to the Trash stays"
# It used to be removed with rm -rf, as root (2026-12-27).
TRASH_OK=0; mkdir -p "$APPS_ROOT/Pkg.app/Contents"; : > "$T/forgot"
uninstall_app Pkg.app > "$T/u.out" 2>&1; is "uninstall_app says so (4: try again next time)" "$?" "4"
[ -d "$APPS_ROOT/Pkg.app/Contents" ] && ok "the app is still there" || bad "the app is gone"
is "no receipt is forgotten for it" "$(cat "$T/forgot")" ""
says "the message names the app" "$(cat "$T/u.out")" "could not move Pkg.app to Trash; left in place"
# Running, it is quit for the first try only: every switch would otherwise
# kill an app that never moves, under whoever had opened it again.
STATE_DIR="$T/state4"; mkdir -p "$STATE_DIR"
sleep 60 & app_pid=$!
app_processes() { kill -0 "$app_pid" 2>/dev/null && echo "$app_pid"; }
uninstall_app Pkg.app > "$T/u.out" 2>&1; is "a running one is refused as well" "$?" "4"
kill -0 "$app_pid" 2>/dev/null && bad "it was not quit for the try" || ok "it was quit for the try"
says "and the message says it was quit" "$(cat "$T/u.out")" "but it was quit"
wait "$app_pid" 2>/dev/null; sleep 60 & app_pid=$!
uninstall_app Pkg.app > "$T/u.out" 2>&1; is "opened again, the next switch still says 4" "$?" "4"
kill -0 "$app_pid" 2>/dev/null && ok "and leaves it running" || bad "and killed it again"
kill "$app_pid" 2>/dev/null; wait "$app_pid" 2>/dev/null
TRASH_OK=1; uninstall_app Pkg.app > "$T/u.out" 2>&1; is "once the Trash takes it, it goes" "$?" "0"
is "and nothing is remembered" "$(cat "$STATE_DIR/trash-refused" 2>/dev/null)" ""

printf '%s passed, %s failed\n' "$PASS" "$FAIL"
[ "$FAIL" -eq 0 ]
