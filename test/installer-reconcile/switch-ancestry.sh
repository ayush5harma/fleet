#!/usr/bin/env bash
# A switch must never remove the app it is running in. Removing Ghostty (the
# owner started that switch from Ghostty) made phase 2 of install-apps.sh quit
# the app with TERM then KILL, which ends the switch mid-activation. The guard
# is in three places, each proved here by effect against fixtures:
#
#   1. scripts/lib/switch-ancestry.sh (user side, where the process ancestry
#      and the environment are intact) names the app bundles the switch
#      descends from;
#   2. nix-switch.sh hands that to the root block as SC_SWITCH_ANCESTRY, the
#      same way for sudo and --gui-auth because both run the one root block;
#   3. install-apps.sh refuses to quit or trash such an app, keeps its install
#      record so the next switch retries, and leaves a marker that
#      pending-setup.sh words as "run the switch from Terminal.app".
#
# No root, no /Applications, no network: APPS_ROOT and HOME are scratch, and
# the "terminal" is a copy of bash living inside a fixture .app bundle, so the
# real kernel process tree is what the ancestry walk reads.
set -u
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
T="$(mktemp -d)"; trap 'kill $(cat "$T"/pids 2>/dev/null) 2>/dev/null; rm -rf "$T"' EXIT
pass=0; fail=0
ok()  { pass=$((pass + 1)); printf '  PASS  %s\n' "$1"; }
bad() { fail=$((fail + 1)); printf '  FAIL  %s\n' "$1"; }
is()  { if [ "$2" = "$3" ]; then ok "$1"; else bad "$1 (want '$3', got '$2')"; fi; }
says(){ case "$2" in *"$3"*) ok "$1" ;; *) bad "$1 -- no '$3' in: $2" ;; esac; }
saysnt(){ case "$2" in *"$3"*) bad "$1 -- '$3' is in: $2" ;; *) ok "$1" ;; esac; }

BASH_BIN="$(command -v bash)"
A="$T/apps"; H="$T/home"
mkdir -p "$A" "$H"

# mkapp <name> <bundle id>: a bundle whose executable is a copy of bash, so a
# process started from it has the bundle's executable as its own image.
mkapp() {
  mkdir -p "$A/$1.app/Contents/MacOS"
  cat >"$A/$1.app/Contents/Info.plist" <<PL
<?xml version="1.0" encoding="UTF-8"?>
<plist version="1.0"><dict>
<key>CFBundleIdentifier</key><string>$2</string>
<key>CFBundleExecutable</key><string>host</string>
</dict></plist>
PL
  cp "$BASH_BIN" "$A/$1.app/Contents/MacOS/host"
}
mkapp Ghostty test.ghostty
mkapp Other test.other

echo "================ 1. the ancestry walk (lib/switch-ancestry.sh) ==========="
LIB="$ROOT/scripts/lib/switch-ancestry.sh"
anc() { env -u __CFBundleIdentifier -u TERM_PROGRAM "$@"; }
# A shell inside the Ghostty fixture runs the walk: its ancestry holds the
# bundle by path, which is how a switch started from a plain terminal tab looks.
out="$("$A/Ghostty.app/Contents/MacOS/host" -c ". '$LIB'; sc_switch_ancestry; true")"
says "a process under the bundle names it by path"   "$out" "path:$A/Ghostty.app"
saysnt "... and names no other bundle"               "$out" "Other.app"
# A helper bundle nested in another is the same application for quitting it:
# the outermost bundle is named (2026-12-01 review; the innermost was emitted).
mkdir -p "$A/Ghostty.app/Contents/Frameworks/Code Helper (Plugin).app/Contents/MacOS"
cp "$BASH_BIN" "$A/Ghostty.app/Contents/Frameworks/Code Helper (Plugin).app/Contents/MacOS/host"
out="$("$A/Ghostty.app/Contents/Frameworks/Code Helper (Plugin).app/Contents/MacOS/host" -c ". '$LIB'; sc_switch_ancestry; true" | grep '^path:' | head -n 1)"
is "a nested helper bundle names the outermost app" "$out" "path:$A/Ghostty.app"
rm -rf "$A/Ghostty.app/Contents/Frameworks"
out="$(bash -c ". '$LIB'; sc_switch_ancestry; true")"
saysnt "a process with no app ancestor names no path" "$out" "path:$A"
out="$(__CFBundleIdentifier=com.mitchellh.ghostty bash -c ". '$LIB'; sc_switch_ancestry; true")"
says "__CFBundleIdentifier survives a daemonised tmux server" "$out" "id:com.mitchellh.ghostty"
out="$(TERM_PROGRAM=Apple_Terminal bash -c ". '$LIB'; sc_switch_ancestry; true")"
says "TERM_PROGRAM Apple_Terminal is Terminal.app"   "$out" "id:com.apple.Terminal"
out="$(TERM_PROGRAM=ghostty bash -c ". '$LIB'; sc_switch_ancestry; true")"
says "TERM_PROGRAM ghostty is Ghostty"               "$out" "id:com.mitchellh.ghostty"
# env -u: this suite may itself run inside a terminal that exported the id.
out="$(env -u __CFBundleIdentifier TERM_PROGRAM=tmux bash -c ". '$LIB'; sc_switch_ancestry; true" | grep '^id:')"
is   "TERM_PROGRAM tmux names no id (it hides the real terminal)" "$out" ""

echo "================ 2. nix-switch hands it to the root block ================"
# write_root_block lifted from the real script; both the sudo path and the
# --gui-auth dialog path run the file it writes, so one assertion covers both.
awk '/^write_root_block\(\) \{/ {p=1} p {print} p && /^\}/ {exit}' "$ROOT/scripts/nix-switch.sh" >"$T/wrb.sh"
[ -s "$T/wrb.sh" ] && ok "lifted write_root_block" || bad "could not lift write_root_block"
# Exported only so shellcheck sees the lifted write_root_block read them.
export ROOT_BLOCK="$T/block.sh" UPDATE=0 REPO="$ROOT"
SWITCH_ANCESTRY="path:/Applications/Ghostty.app|id:com.mitchellh.ghostty"
# shellcheck disable=SC1091
. "$T/wrb.sh"; write_root_block /nix/store/fake-system
got="$(env -u SC_SWITCH_ANCESTRY bash -c "$(grep '^export SC_SWITCH_ANCESTRY' "$ROOT_BLOCK") ; printf %s \"\$SC_SWITCH_ANCESTRY\"")"
is "the block exports the ancestry, byte for byte" "$got" "$SWITCH_ANCESTRY"
SWITCH_ANCESTRY=""; write_root_block /nix/store/fake-system
grep -q 'SC_SWITCH_ANCESTRY' "$ROOT_BLOCK" && bad "an empty ancestry still wrote an export" || ok "no ancestry, no export"
grep -n 'sc_switch_ancestry' "$ROOT/scripts/nix-switch.sh" | grep -q . \
  && ok "nix-switch computes it on the user side" || bad "nix-switch never calls sc_switch_ancestry"

echo "================ 3. install-apps: phase 2 refuses the host app ==========="
cat >"$T/manifest.json" <<'EOF'
{ "apps": {}, "unmanaged": { "common": { "leave": [] }, "testhost": { "mode": "report", "leave": [] } } }
EOF
mkdir -p "$T/cache/common"
# reset: a record for the removed entry, the app in place and "running".
reset() {
  rm -rf "$H/.local" "$H/.cache" "$H/.Trash"
  mkdir -p "$H/.local/state/nix-app-installer/installed" "$H/.cache/system-config"
  printf 'sha=x\nfingerprint=y\napp=Ghostty.app\n' >"$H/.local/state/nix-app-installer/installed/common__Ghostty.dmg"
  rm -rf "$A/Ghostty.app"; mkapp Ghostty test.ghostty
  : >"$T/pids"
}
# run_ia [extra env...]: the real install-apps.sh, as it runs in activation
# (HOME override, scratch /Applications).
run_ia() {
  env HOME="$H" APPS_ROOT="$A" "$@" "$BASH_BIN" "$ROOT/scripts/install-apps.sh" \
    --manifest "$T/manifest.json" --host testhost "$T/cache" 2>&1
}
# start_running: the app is running (a loop in its own executable image).
start_running() { "$A/Ghostty.app/Contents/MacOS/host" -c 'while :; do sleep 1; done' & echo $! >>"$T/pids"; RUN_PID=$!; sleep 0.3; }
rec="$H/.local/state/nix-app-installer/installed/common__Ghostty.dmg"
marker="$H/.cache/system-config/switch-host-app.pending"

reset; start_running
out="$(run_ia SC_SWITCH_ANCESTRY="path:$A/Ghostty.app")"
says   "refuses by bundle path, with one clear line"   "$out" "Ghostty.app: this switch was started from it"
[ -d "$A/Ghostty.app" ] && ok "the bundle is still in place"   || bad "the bundle was trashed"
kill -0 "$RUN_PID" 2>/dev/null && ok "the running app was not killed" || bad "the running app was killed"
[ -f "$rec" ] && ok "its install record is kept for the next switch" || bad "the install record was dropped"
grep -qx 'Ghostty.app' "$marker" 2>/dev/null && ok "a pending marker names it" || bad "no pending marker"
[ ! -e "$H/.Trash" ] || [ -z "$(ls -A "$H/.Trash" 2>/dev/null)" ] && ok "nothing reached the Trash" || bad "the Trash holds something"
kill "$RUN_PID" 2>/dev/null

reset; start_running
out="$(run_ia SC_SWITCH_ANCESTRY="id:test.ghostty")"
says   "refuses by bundle id too (a tmux server hides the ancestry)" "$out" "this switch was started from it"
[ -d "$A/Ghostty.app" ] && [ -f "$rec" ] && kill -0 "$RUN_PID" 2>/dev/null \
  && ok "bundle, record and process all untouched" || bad "the id match did not protect the app"
kill "$RUN_PID" 2>/dev/null

reset; start_running
out="$(run_ia SC_SWITCH_ANCESTRY="path:$A/Other.app|id:test.other")"
saysnt "an unrelated ancestor does not block the uninstall" "$out" "this switch was started from it"
[ ! -d "$A/Ghostty.app" ] && ok "the app is trashed" || bad "the app was not removed"
[ ! -f "$rec" ] && ok "and its record is dropped" || bad "the record outlived the uninstall"
[ ! -e "$marker" ] && ok "no pending marker" || bad "a marker was left for a removed app"
kill "$RUN_PID" 2>/dev/null

reset; start_running
out="$(run_ia)"
[ ! -d "$A/Ghostty.app" ] && [ ! -f "$rec" ] && ok "no ancestry at all (boot-time activation): uninstalls as before" \
  || bad "the guard changed the unguarded behaviour"
kill "$RUN_PID" 2>/dev/null

reset
env HOME="$H" APPS_ROOT="$A" SC_SWITCH_ANCESTRY="id:test.ghostty" "$BASH_BIN" "$ROOT/scripts/install-apps.sh" \
  --dry-run --manifest "$T/manifest.json" --host testhost "$T/cache" >"$T/dry.out" 2>&1
says   "a dry run says it would skip"  "$(cat "$T/dry.out")" "this switch was started from it"
[ ! -e "$marker" ] && [ -f "$rec" ] && ok "a dry run writes no marker and keeps the record" || bad "a dry run wrote state"

echo "================ 4. the retry: from Terminal.app the app goes ============="
reset
run_ia SC_SWITCH_ANCESTRY="id:test.ghostty" >/dev/null
out="$(run_ia SC_SWITCH_ANCESTRY="id:com.apple.Terminal")"
[ ! -d "$A/Ghostty.app" ] && [ ! -f "$rec" ] && ok "the next switch, from another terminal, trashes it and drops the record" \
  || bad "the deferred app was not removed on the retry"
[ ! -e "$marker" ] && ok "and the marker is cleared" || bad "the marker outlived the removal"

echo "================ 5. the whole chain: real ancestry into install-apps ======"
reset; start_running
# What nix-switch does, minus sudo: the walk runs inside the terminal's process
# tree, and the value goes into the environment of the root step.
out="$("$A/Ghostty.app/Contents/MacOS/host" -c "
  . '$LIB'
  anc=\"\$(sc_switch_ancestry | paste -sd '|' -)\"
  env HOME='$H' APPS_ROOT='$A' SC_SWITCH_ANCESTRY=\"\$anc\" '$BASH_BIN' '$ROOT/scripts/install-apps.sh' \
    --manifest '$T/manifest.json' --host testhost '$T/cache' 2>&1; true")"
says "a switch started inside the bundle's process tree is refused" "$out" "this switch was started from it"
[ -d "$A/Ghostty.app" ] && [ -f "$rec" ] && ok "bundle and record survive" || bad "the chain did not protect the app"
kill "$RUN_PID" 2>/dev/null

echo "================ 5b. a lost variable: state file, then the process chain ="
# run_noenv [env...]: install-apps with SC_SWITCH_ANCESTRY unset, the way a
# root step that lost the variable would run; the state file is the scratch one.
SF="$H/.cache/system-config/switch-ancestry"
run_noenv() { env -u SC_SWITCH_ANCESTRY HOME="$H" APPS_ROOT="$A" "$@" "$BASH_BIN" "$ROOT/scripts/install-apps.sh" \
  --manifest "$T/manifest.json" --host testhost "$T/cache" 2>&1; }
# Output redirected, else the $(...) that calls this waits for the sleep to end.
alive_pid() { sleep 300 >/dev/null 2>&1 & echo $! >>"$T/pids"; printf '%s' $!; }
protected() { [ -d "$A/Ghostty.app" ] && [ -f "$rec" ]; }
# shellcheck disable=SC1090
. "$LIB"

reset; start_running; LIVE="$(alive_pid)"
sc_switch_ancestry_state_write "$SF" "$LIVE" "id:test.ghostty"
run_noenv >/dev/null
protected && ok "no variable, fresh file with a live pid: the app is protected" || bad "the state file did not protect the app"
kill "$RUN_PID" 2>/dev/null

reset; start_running
printf 'pid=%s\nepoch=%s\nancestry=id:test.ghostty\n' "$LIVE" "$(( $(date +%s) - 4 * 3600 ))" >"$SF"
run_noenv >/dev/null
protected && bad "a stale file (4 h) still protected the app" || ok "a stale file is ignored"
kill "$RUN_PID" 2>/dev/null

reset; start_running
DEAD="$(sleep 0 & p=$!; wait $p; echo $p)"
sc_switch_ancestry_state_write "$SF" "$DEAD" "id:test.ghostty"
run_noenv >/dev/null
protected && bad "a file with a dead pid still protected the app" || ok "a dead pid is ignored"
kill "$RUN_PID" 2>/dev/null

reset; start_running
sc_switch_ancestry_state_write "$SF" "$LIVE" "id:test.ghostty"
run_ia SC_SWITCH_ANCESTRY="id:com.apple.Terminal" >/dev/null
protected && bad "the file overrode a present variable" || ok "a present variable wins over the file"
kill "$RUN_PID" 2>/dev/null
rm -f "$SF"

# The last fallback, through the lib seam: no real terminal needed.
cat >"$T/stub-lib.sh" <<'STUB'
sc_switch_ancestry() { printf 'id:test.ghostty\n'; }
sc_switch_ancestry_state_read() { return 1; }
STUB
cat >"$T/empty-lib.sh" <<'STUB'
sc_switch_ancestry() { :; }
sc_switch_ancestry_state_read() { return 1; }
STUB
reset; start_running
run_noenv SC_SWITCH_ANCESTRY_LIB="$T/stub-lib.sh" >/dev/null
protected && ok "no variable and no file: the process chain protects the app" || bad "the fallback chain did not protect the app"
kill "$RUN_PID" 2>/dev/null
reset; start_running
run_noenv SC_SWITCH_ANCESTRY_LIB="$T/empty-lib.sh" >/dev/null
protected && bad "an empty chain protected the app" || ok "an empty chain changes nothing (boot-time activation)"
kill "$RUN_PID" 2>/dev/null

grep -q 'sc_switch_ancestry_state_write "\$SWITCH_ANCESTRY_FILE"' "$ROOT/scripts/nix-switch.sh" \
  && ok "nix-switch writes the state file" || bad "nix-switch does not write the state file"
grep -q 'rm -f "\$SWITCH_ANCESTRY_FILE"' "$ROOT/scripts/nix-switch.sh" \
  && ok "and removes it when the switch ends" || bad "nix-switch never removes the state file"

echo "================ 6. pending-setup words it ================================"
awk '/^# .. Switch started from an app being removed/,/^# .. App Store sign-in/' "$ROOT/scripts/pending-setup.sh" >"$T/pend.block"
[ -s "$T/pend.block" ] && ok "lifted the pending block" || bad "pending-setup has no switch-host-app block"
# Run the block with `item` defined: it is a plain bash fragment.
runpend() { HOME="$H" APPS_ROOT="$A" bash -c "item() { printf '%s :: %s\n' \"\$1\" \"\$2\"; }; $(cat "$T/pend.block")" 2>&1; }
reset; printf 'Ghostty.app\n' >"$marker"
out="$(runpend)"
says "the app still there: an item names it and Terminal.app" "$out" "Ghostty.app"
says "... and says to run the switch from Terminal"           "$out" "Terminal"
rm -rf "$A/Ghostty.app"
out="$(runpend)"
is "the app gone: silent" "$out" ""
[ ! -e "$marker" ] && ok "and the stale marker is dropped" || bad "the stale marker stayed"

printf '\n%d passed, %d failed\n' "$pass" "$fail"
[ "$fail" -eq 0 ]
