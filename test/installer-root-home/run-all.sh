#!/usr/bin/env bash
# shellcheck disable=SC2034  # variables are read by the functions lifted from install-apps.sh
# What a root install-apps does with the user's home and with /Applications
# (security review, 2026-12-13). The threat is a process of the admin user,
# which can plant files and symlinks under ~/.cache, ~/.Trash and in
# /Applications (root:admin 0775), and so make root act for it. Covered:
#   H1  the App Store and switch-host markers are written AS THE USER, and
#       root chowns nothing under the home
#   H3  root never runs xcodebuild or xcode-select -s (M1: and no stamp file)
#   H2  system-domain state is cleaned only for an app a record installed, and
#       nothing keyed by a bundle id another installed app also carries
#   L1  the cache hash is taken of a regular file only, with the user's rights,
#       under a bound
#   L2  a bundle goes to the Trash as the user, never `chown -R` through a path
#       the user controls
#
# The root-only half CANNOT run here: this runs as a user. What is exercised is
# the code's own choices through its seams: `id` is a function that answers 0,
# user_run and /usr/bin/sudo are recorders that run the command as the test
# user, and /Library is rewritten to a scratch directory in the lifted text.
# What is not proved: that sudo -u really drops to the owner, that a planted
# link is really refused by the kernel for that user, and the stage-and-hand-over
# path against a root-owned bundle on a real volume.
#
#   bash test/installer-root-home/run-all.sh
# INSTALL_APPS=<file> runs it against another copy of the script (the red proof:
# the tree's parent commit).
set -uo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
IA="${INSTALL_APPS:-$ROOT/scripts/install-apps.sh}"
T="$(mktemp -d)"
trap 'rm -rf "$T"' EXIT
pass=0; fail=0
is()   { if [ "$2" = "$3" ]; then pass=$((pass + 1)); else fail=$((fail + 1)); printf 'FAIL: %s\n  got:  %s\n  want: %s\n' "$1" "$2" "$3"; fi; }
says() { case "$2" in *"$3"*) pass=$((pass + 1)) ;; *) fail=$((fail + 1)); printf 'FAIL: %s\n  wanted to see: %s\n  in: %s\n' "$1" "$3" "$2" ;; esac; }
saysnt() { case "$2" in *"$3"*) fail=$((fail + 1)); printf 'FAIL: %s\n  did not want: %s\n  in: %s\n' "$1" "$3" "$2" ;; *) pass=$((pass + 1)) ;; esac; }

# shellcheck source=scripts/lib/proc.sh
. "$ROOT/scripts/lib/proc.sh"
# lift <function> [sed expression]: the function's text out of the script,
# optionally rewritten, sourced here. An absent function lifts nothing.
# shellcheck disable=SC1090
lift() {
  awk -v f="$1" '$0 ~ "^"f"\\(\\) \\{" {p=1} p{print} /^\}/{if(p)exit}' "$IA" > "$T/fn.$1.sh"
  if [ -n "${2:-}" ]; then sed -i '' -e "$2" "$T/fn.$1.sh"; fi
  . "$T/fn.$1.sh"
}

MY_UID="$(command id -u)"
FAKE_UID=""   # empty: the real id; 0: a root run
id() { if [ "$1" = -u ] && [ -n "$FAKE_UID" ]; then echo "$FAKE_UID"; else command id "$@"; fi; }
# user_run: what a root run does to touch the user's tree; here it records the
# call and runs it as the test user. A command whose first path starts with
# $T/needroot fails, as a move of a root-owned bundle would for the user.
user_run() {
  printf '%s\n' "$*" >> "$T/user_run.calls"
  case "$*" in "/bin/mv -- $T/needroot"*) return 1 ;; esac
  "$@"
}
# chown is recorded and then done (to the test user's own uid, so it is real).
chown() { printf '%s\n' "$*" >> "$T/chown.calls"; command chown "$@"; }
launchctl() { printf '%s\n' "$*" >> "$T/launchctl.calls"; return 0; }
ROOT_STATE=1
HOME_OWNER="$MY_UID"

# ── H1: the markers are the user's, written by the user ─────────────────────
echo "== H1 markers"
lift switch_host_app_note; lift switch_host_app_clear
SWITCH_HOST_APP_MARKER="$T/h1/.cache/system-config/switch-host-app.pending"
: > "$T/user_run.calls"; : > "$T/chown.calls"
switch_host_app_note "Alpha.app"; switch_host_app_note "Beta.app"; switch_host_app_note "Alpha.app"
is "H1: the marker holds each name once" "$(tr '\n' ' ' < "$SWITCH_HOST_APP_MARKER" 2>/dev/null)" "Alpha.app Beta.app "
says "H1: the write went through the user (user_run)" "$(cat "$T/user_run.calls")" "$SWITCH_HOST_APP_MARKER"
is "H1: root chowned nothing" "$(wc -l < "$T/chown.calls" | tr -d ' ')" "0"
switch_host_app_clear "Alpha.app"
is "H1: clearing one name keeps the other" "$(cat "$SWITCH_HOST_APP_MARKER" 2>/dev/null)" "Beta.app"
switch_host_app_clear "Beta.app"
is "H1: clearing the last removes the file" "$(test -e "$SWITCH_HOST_APP_MARKER" && echo there || echo gone)" "gone"
# A symlinked directory: root itself must not be the one following it.
mkdir -p "$T/h1/victim"; rm -rf "$T/h1/.cache"; mkdir -p "$T/h1/.cache"; ln -s "$T/h1/victim" "$T/h1/.cache/system-config"
: > "$T/user_run.calls"; : > "$T/chown.calls"
switch_host_app_note "Gamma.app"
is "H1: with the directory a symlink, still no chown and the write is the user's" \
   "$(wc -l < "$T/chown.calls" | tr -d ' ') $(grep -c 'sh' "$T/user_run.calls" | tr -d ' ')" "0 1"

lift install_mas
APPSTORE_SESSION_MARKER="$T/h1b/.cache/system-config/appstore-session.missing"
INSTALLER_PREFIX=(); CURRENT_DEST=common/Tool.mas
manifest_field() { case "$2" in *mas_id*) echo 4242 ;; *) printf 'Tool.app\n' ;; esac; }
ensure_sudo() { return 0; }
printf '#!/bin/sh\necho "Error: Please sign in to the App Store" ; exit 1\n' > "$T/mas"; chmod +x "$T/mas"
MAS_BIN="$T/mas"
printf 'mas_id=4242\n' > "$T/Tool.mas"
: > "$T/user_run.calls"; : > "$T/chown.calls"
install_mas "$T/Tool.mas" > "$T/mas.out" 2>&1
is "H1: the App Store marker names the waiting bundle" "$(cat "$APPSTORE_SESSION_MARKER" 2>/dev/null)" "Tool.app"
says "H1: and was written through the user" "$(cat "$T/user_run.calls")" "$APPSTORE_SESSION_MARKER"
is "H1: with no chown of its directory or the marker" "$(wc -l < "$T/chown.calls" | tr -d ' ')" "0"
printf '#!/bin/sh\necho done; exit 0\n' > "$T/mas"
: > "$T/user_run.calls"
install_mas "$T/Tool.mas" > "$T/mas.out" 2>&1
is "H1: a good install removes the marker, as the user" "$(test -e "$APPSTORE_SESSION_MARKER" && echo there || echo gone) $(grep -c '/bin/rm -f' "$T/user_run.calls" | tr -d ' ')" "gone 1"

echo "== the App Store does not answer"
# Measured 2026-12-31: `mas get` printed nothing and waited out its bound on
# every switch, which read as a hang at the sudo prompt, and each cancelled
# switch left its `mas get` running.
lift bounded_capture
printf '#!/bin/sh\necho $$ > "%s/mas.pid"\nexec sleep 30\n' "$T" > "$T/mas"
: > "$T/user_run.calls"
MAS_WAIT_SECS=2 install_mas "$T/Tool.mas" > "$T/mas.out" 2>&1; rc=$?
is "no answer inside the bound fails the entry" "$rc" "1"
says "it says beforehand what it waits for" "$(cat "$T/mas.out")" "Waiting for the App Store, up to 2 s"
says "  and that it is not sudo" "$(cat "$T/mas.out")" "not waiting for sudo"
says "it says what to do" "$(cat "$T/mas.out")" "the App Store did not answer in 2 s"
says "  and how to leave the app out" "$(cat "$T/mas.out")" "sc.apps.skip"
is "the marker names the waiting bundle, for pending" "$(cat "$APPSTORE_SESSION_MARKER" 2>/dev/null)" "Tool.app"
says "  written through the user" "$(cat "$T/user_run.calls")" "$APPSTORE_SESSION_MARKER"
is "the mas it started is stopped" "$(kill -0 "$(cat "$T/mas.pid")" 2>/dev/null && echo running || echo stopped)" "stopped"
rm -f "$APPSTORE_SESSION_MARKER"
# A long wait is counted aloud (every 60 s; every second here).
out="$(BOUNDED_BEAT="the Store" BOUNDED_BEAT_SECS=1 bounded_capture 3 0.5 "$T/beat.out" sleep 30)"; rc=$?
is "a bounded wait with a beat still ends at its bound" "$rc" "124"
says "  and says it is still waiting" "$out" "still waiting for the Store (2 s)"
out="$(bounded_capture 2 0.5 "$T/beat.out" sleep 30)"
is "  without a beat it says nothing" "$out" ""
# A cancelled run takes the bounded command with it, and dies of the signal.
bash -c "$(declare -f bounded_capture); bounded_capture 60 1 '$T/cancel.out' /bin/sh -c 'echo \$\$ > \"$T/cancel.pid\"; exec sleep 60'" &
runner=$!
for _ in $(seq 1 50); do [ -s "$T/cancel.pid" ] && break; sleep 0.3; done
is "the bounded command started" "$([ -s "$T/cancel.pid" ] && echo yes || echo no)" "yes"
kill -TERM "$runner"; wait "$runner" 2>/dev/null; rc=$?
is "a terminated run dies of the signal, not of an exit" "$rc" "143"
sleep 0.3
is "and its bounded command is stopped" "$(kill -0 "$(cat "$T/cancel.pid")" 2>/dev/null && echo running || echo stopped)" "stopped"
kill -9 "$(cat "$T/cancel.pid")" 2>/dev/null
# Ctrl-C in a terminal: the whole process group gets SIGINT. The bounded
# command, started in the background, ignores it; the run must stop it AND
# still die of the interrupt, or a caller that survives a failed step
# (activation does: `step || warn`) would carry on past the Ctrl-C.
cat > "$T/inner.sh" <<EOF
$(declare -f bounded_capture)
bounded_capture 60 1 "$T/group.out" /bin/sh -c 'echo \$\$ > "$T/group.pid"; exec sleep 60'
EOF
printf 'bash "%s/inner.sh" || echo "step failed rc=$?" >> "%s/outer.said"\necho "carried on" >> "%s/outer.said"\n' "$T" "$T" "$T" > "$T/outer.sh"
perl -e '$SIG{INT} = "DEFAULT"; setpgrp(0, 0); exec @ARGV' bash "$T/outer.sh" &
group=$!
for _ in $(seq 1 50); do [ -s "$T/group.pid" ] && break; sleep 0.3; done
is "the bounded command started" "$([ -s "$T/group.pid" ] && echo yes || echo no)" "yes"
kill -INT -- "-$group"; wait "$group" 2>/dev/null; rc=$?
sleep 0.3
is "Ctrl-C: the caller dies of the interrupt too" "$rc" "130"
is "  and never carries on" "$(cat "$T/outer.said" 2>/dev/null)" ""
is "  and the bounded command is stopped" "$(kill -0 "$(cat "$T/group.pid")" 2>/dev/null && echo running || echo stopped)" "stopped"
kill -9 "$(cat "$T/group.pid")" 2>/dev/null

echo "== the App Store reminder follows the manifest"
# The marker names bundles an App Store entry waits to install. An entry that
# left the manifest (removed, or skipped) can never clear it by installing.
lift appstore_marker_prune
HOST=testhost
cat > "$T/prune.json" <<'EOF'
{ "apps": {
    "common/Tool.mas":    { "resolver": "mas", "produces": ["Tool.app"] },
    "testhost/Own.mas":   { "resolver": "mas", "produces": ["Own.app"] },
    "otherhost/Far.mas":  { "resolver": "mas", "produces": ["Far.app"] },
    "common/Plain.dmg":   { "url": "https://example.com/p.dmg", "produces": ["Plain.app"] } } }
EOF
MANIFEST="$T/prune.json"
mkdir -p "$(dirname "$APPSTORE_SESSION_MARKER")"
printf 'Tool.app\nOwn.app\n' > "$APPSTORE_SESSION_MARKER"; : > "$T/user_run.calls"
appstore_marker_prune
is "every name still has its entry: the marker is untouched" "$(tr '\n' '|' < "$APPSTORE_SESSION_MARKER")" "Tool.app|Own.app|"
saysnt "  and nothing is written" "$(cat "$T/user_run.calls")" "printf"
printf 'Tool.app\nGone.app\nFar.app\nPlain.app\n' > "$APPSTORE_SESSION_MARKER"; : > "$T/user_run.calls"
appstore_marker_prune
is "names no App Store entry of this Mac produces are dropped" "$(tr '\n' '|' < "$APPSTORE_SESSION_MARKER")" "Tool.app|"
says "  written through the user" "$(cat "$T/user_run.calls")" "$APPSTORE_SESSION_MARKER"
printf 'Gone.app\n' > "$APPSTORE_SESSION_MARKER"
appstore_marker_prune
is "the last name gone: the marker goes too" "$(test -e "$APPSTORE_SESSION_MARKER" && echo there || echo gone)" "gone"
printf 'Tool.app\n' > "$APPSTORE_SESSION_MARKER"
MANIFEST="$T/no-such.json" appstore_marker_prune
is "a manifest that cannot be read changes nothing" "$(tr '\n' '|' < "$APPSTORE_SESSION_MARKER")" "Tool.app|"
printf '{ "apps": { "common/Plain.dmg": { "url": "https://example.com/p.dmg" } } }' > "$T/nomas.json"
MANIFEST="$T/nomas.json" appstore_marker_prune
is "no App Store entry left at all: the marker goes" "$(test -e "$APPSTORE_SESSION_MARKER" && echo there || echo gone)" "gone"
rm -f "$APPSTORE_SESSION_MARKER"; : > "$T/user_run.calls"
appstore_marker_prune; rc=$?
is "no marker: nothing to do" "$rc" "0"

# ── H3 + M1: root never runs xcodebuild or xcode-select -s ──────────────────
echo "== H3 xcode"
mkdir -p "$T/xbin" "$T/xapps/Xcode.app/Contents/Developer" "$T/xhome"
DEV="$T/xapps/Xcode.app/Contents/Developer"
# sudo records the call and runs what follows `--` with VIA_SUDO set, so a stub
# xcodebuild can say whether it ran as the user or directly.
cat > "$T/xbin/sudo" <<'EOS'
#!/bin/sh
echo "sudo $*" >> "$XCALLS"
while [ "$1" != "--" ]; do shift; done; shift
VIA_SUDO=1 exec "$@"
EOS
cat > "$T/xbin/xcodebuild" <<'EOS'
#!/bin/sh
echo "xcodebuild $* via=${VIA_SUDO:-direct}" >> "$XCALLS"
case "$1" in -checkFirstLaunchStatus) exit "$(cat "$XDIR/gate-rc")" ;; *) exit 0 ;; esac
EOS
cat > "$T/xbin/xcode-select" <<'EOS'
#!/bin/sh
echo "xcode-select $*" >> "$XCALLS"
[ "$1" = -p ] && cat "$XDIR/cur"
exit 0
EOS
chmod +x "$T/xbin/"*
export XCALLS="$T/xcalls" XDIR="$T/xbin"
lift xcode_first_launch_clean "s#/usr/bin/sudo#$T/xbin/sudo#g; s#/usr/bin/xcodebuild#$T/xbin/xcodebuild#g"
lift xcode_prepare_developer_dir "s#/usr/bin/xcodebuild#$T/xbin/xcodebuild#g; s#/usr/bin/xcode-select#$T/xbin/xcode-select#g; s#/Applications/Xcode.app#$T/xapps/Xcode.app#g"
XCODE_XCODEBUILD="$T/xbin/xcodebuild"; XCODE_SELECT="$T/xbin/xcode-select"
APPS_ROOT="$T/xapps"; DRY_RUN=0
export HOME="$T/xhome"
xrun() {  # xrun <fake uid|""> <current dev dir> <gate rc>
  : > "$XCALLS"; FAKE_UID="$1"; printf '%s\n' "$2" > "$XDIR/cur"; echo "$3" > "$XDIR/gate-rc"
  xcode_prepare_developer_dir > "$T/x.out" 2>&1 < /dev/null
  FAKE_UID=""
}
xrun 0 "$DEV" 0
is "H3: a root run on a Mac that is set up says nothing" "$(cat "$T/x.out")" ""
is "H3: and checked the gate only as the user" "$(grep -c '^xcodebuild' "$XCALLS") $(grep -c 'via=direct' "$XCALLS")" "1 0"
xrun 0 /Library/Developer/CommandLineTools 1
says "H3: root, wrong developer directory: it prints the sudo line" "$(cat "$T/x.out")" "sudo xcode-select -s $DEV && sudo xcodebuild -license accept && sudo xcodebuild -runFirstLaunch"
saysnt "H3: root never selects a developer directory" "$(cat "$XCALLS")" "xcode-select -s"
saysnt "H3: root never accepts the licence" "$(cat "$XCALLS")" "-license"
saysnt "H3: root never runs the first-launch tasks" "$(cat "$XCALLS")" "-runFirstLaunch"
saysnt "H3: no xcodebuild runs directly as root" "$(cat "$XCALLS")" "via=direct"
xrun 0 "$DEV" 1
says "H3: root, gate open: the same line, and the status was taken as the user" "$(cat "$T/x.out")" "licence or first-launch tasks are not done"
saysnt "H3: ... without a direct xcodebuild" "$(cat "$XCALLS")" "via=direct"
HOME_OWNER=""
xrun 0 "$DEV" 0
says "H3: root that cannot name the user runs no xcodebuild at all and prints the line" "$(cat "$T/x.out")" "Run once:"
is "H3: ... (no xcodebuild call)" "$(grep -c '^xcodebuild' "$XCALLS")" "0"
HOME_OWNER="$MY_UID"
is "M1: no stamp file was created under the home by any of these runs" "$(find "$T/xhome" -mindepth 1 | wc -l | tr -d ' ')" "0"
DRY_RUN=1; xrun 0 /Library/Developer/CommandLineTools 1
says "H3: a dry run says what it would tell the owner" "$(cat "$T/x.out")" "[dry-run]"
is "H3: ... and runs nothing as root" "$(grep -c 'via=direct\|xcode-select -s' "$XCALLS")" "0"
DRY_RUN=0
rm -rf "$T/xapps/Xcode.app"; xrun 0 /Library/Developer/CommandLineTools 1
is "H3: no Xcode installed: silent, nothing run" "$(cat "$T/x.out")$(wc -l < "$XCALLS" | tr -d ' ')" "0"
mkdir -p "$DEV"

# ── H2: system state only for an app a record installed; shared ids left ────
echo "== H2 cleanup"
export HOME="$T/h2home"
SYS="$T/syslib"
APPS_ROOT="$T/h2apps"
mkdir -p "$HOME/Library/Preferences" "$HOME/.Trash"
declare -A OTHER_BUNDLE_IDS=(); OTHER_BUNDLE_IDS_BUILT=0
lift safe_bundle_id; lift other_bundle_ids; lift id_carried_elsewhere; lift owned_by_other_app
lift trash_move; lift trash_state_item
# /Library is rewritten to a scratch directory in the lifted text: the absolute
# system paths are preceded by a space or a quote, the home ones by a $HOME.
lift cleanup_bundle_state "s# /Library/# $SYS/#g; s#\"/Library/#\"$SYS/#g"
IT_STAGE_PARENT="$T/stage"; mkdir -p "$IT_STAGE_PARENT"
# Root hands over only what root owns (IT_STAGE_UID, 0 in production); the
# test's files are the test user's, so that is the owner it expects here.
IT_STAGE_UID="$MY_UID"
mkapp() {  # mkapp <name> <bundle id>
  mkdir -p "$APPS_ROOT/$1.app/Contents"
  printf '<?xml version="1.0" encoding="UTF-8"?>\n<plist version="1.0"><dict><key>CFBundleIdentifier</key><string>%s</string></dict></plist>\n' "$2" > "$APPS_ROOT/$1.app/Contents/Info.plist"
}
seed_sys() {
  rm -rf "$SYS" "$HOME/Library" "$HOME/.Trash"; mkdir -p "$SYS/LaunchDaemons" "$SYS/PrivilegedHelperTools" "$SYS/Application Support/com.vendor.daemon" "$SYS/Preferences" "$HOME/Library/Preferences" "$HOME/Library/Application Support/com.vendor.daemon" "$HOME/.Trash"
  : > "$SYS/LaunchDaemons/com.vendor.daemon.plist"; : > "$SYS/PrivilegedHelperTools/com.vendor.daemon.helper"
  : > "$SYS/Preferences/com.vendor.daemon.plist"; : > "$SYS/Application Support/com.vendor.daemon/x"
  : > "$HOME/Library/Preferences/com.vendor.daemon.plist"
  : > "$T/launchctl.calls"; : > "$T/chown.calls"; : > "$T/user_run.calls"
  OTHER_BUNDLE_IDS=(); OTHER_BUNDLE_IDS_BUILT=0
}
sysleft() { find "$SYS" -type f | wc -l | tr -d ' '; }
DRY_RUN=0; FAKE_UID=0
rm -rf "$APPS_ROOT"; mkapp Planted com.vendor.daemon
seed_sys
out=$(cleanup_bundle_state com.vendor.daemon Planted "$APPS_ROOT/Planted.app" 0 2>&1)
is "H2: an unmanaged app does not remove another vendor's launch daemon, helper, preferences or support files" "$(sysleft)" "4"
is "H2: ... and no launchctl bootout system/... is issued" "$(grep -c 'system/' "$T/launchctl.calls")" "0"
says "H2: it names what it left and why" "$out" "left alone: system-wide state for com.vendor.daemon"
is "H2: user-domain state is still cleaned for it" "$(test -e "$HOME/Library/Preferences/com.vendor.daemon.plist" && echo kept || echo moved)" "moved"
seed_sys
out=$(cleanup_bundle_state com.vendor.daemon Planted "$APPS_ROOT/Planted.app" 1 2>&1)
is "H2: an app a record installed has its system state moved (control)" "$(sysleft)" "0"
says "H2: ... after its daemon is booted out" "$(cat "$T/launchctl.calls")" "bootout system/com.vendor.daemon"
is "H2: ... and nothing chowned a path under the home" "$(grep -c "$HOME" "$T/chown.calls")" "0"
# Another installed bundle carries the same id: nothing keyed by it is moved.
mkapp Real com.vendor.daemon
seed_sys
out=$(cleanup_bundle_state com.vendor.daemon Planted "$APPS_ROOT/Planted.app" 1 2>&1)
is "H2: a second bundle with the same id keeps all system state in place" "$(sysleft)" "4"
is "H2: ... and the user-domain state too" "$(test -e "$HOME/Library/Preferences/com.vendor.daemon.plist" && echo kept || echo moved)" "kept"
says "H2: ... and the line names the other bundle" "$out" "Real.app, still installed, carries the same bundle id"
OTHER_BUNDLE_IDS=(); OTHER_BUNDLE_IDS_BUILT=0
CLEANUP_APP_PATH="$APPS_ROOT/Planted.app"   # cleanup_bundle_state sets this for the bundle it runs for
is "H2: owned_by_other_app: a file named exactly by a shared id is the other app's" \
   "$(owned_by_other_app "$SYS/LaunchDaemons/com.vendor.daemon.plist" com.vendor.daemon && echo owned || echo ours)" "owned"
rm -rf "$APPS_ROOT/Real.app"; OTHER_BUNDLE_IDS=(); OTHER_BUNDLE_IDS_BUILT=0
is "H2: ... and ours once no other bundle carries the id" \
   "$(owned_by_other_app "$SYS/LaunchDaemons/com.vendor.daemon.plist" com.vendor.daemon && echo owned || echo ours)" "ours"
FAKE_UID=""

# ── L2: the Trash move is the user's ─────────────────────────────────────────
echo "== L2 trash"
export HOME="$T/l2home"; mkdir -p "$HOME"
HOME_OWNER="$MY_UID"
lift uninstall_app
safe_app_rel() { return 0; }; app_path_unlinked() { return 0; }; switch_host_app_clear() { :; }
switch_descends_from() { return 1; }; app_processes() { :; }; cleanup_bundle_state() { :; }; ensure_sudo() { return 0; }
bundle_pkgids() { :; }
INSTALLER_PREFIX=(); UNMANAGED_UNINSTALL=0; DRY_RUN=0; APPS_ROOT="$T/l2apps"
mkapp Doomed org.example.doomed
: > "$T/chown.calls"; : > "$T/user_run.calls"; FAKE_UID=0
out=$(uninstall_app Doomed.app 2>&1)
FAKE_UID=""
is "L2: the bundle reached the Trash" "$(find "$HOME/.Trash" -maxdepth 1 -name 'Doomed.app.*' | wc -l | tr -d ' ')" "1"
is "L2: and left /Applications" "$(test -e "$APPS_ROOT/Doomed.app" && echo there || echo gone)" "gone"
is "L2: nothing under the home was chowned" "$(grep -c "$HOME" "$T/chown.calls")" "0"
says "L2: the Trash was made and entered as the user" "$(cat "$T/user_run.calls")" "/bin/mkdir -p -- $HOME/.Trash"
# A bundle only root can move goes through a root-owned stage, handed over with -h.
mkdir -p "$T/needroot/Rooty.app/Contents"; echo data > "$T/needroot/Rooty.app/Contents/f"
: > "$T/chown.calls"; FAKE_UID=0
trash_move "$T/needroot/Rooty.app" "$HOME/.Trash/Rooty.app.1"; rc=$?
FAKE_UID=""
is "L2: a bundle the user cannot move still reaches the Trash" "$rc $(cat "$HOME/.Trash/Rooty.app.1/Contents/f" 2>/dev/null)" "0 data"
# The item first (-hR, never through a link), the still-closed stage directory
# after it and without -R: nobody could add a name for a recursive chown to take.
is "L2: it was handed over inside the stage directory, the item with -hR and then the directory alone" \
   "$(awk '{ print ($1 == "-hR" && $3 ~ /install-apps-trash\.[^\/]*\/item$/) ? "item" : (NF == 2 && $2 ~ /install-apps-trash\.[^\/]*$/) ? "dir" : "other:" $0 }' "$T/chown.calls" | tr '\n' ' ')" "item dir "
is "L2: the stage directory is gone" "$(find "$T/stage" -mindepth 1 -maxdepth 1 -name 'install-apps-trash.*' | wc -l | tr -d ' ')" "0"
# A move that cannot finish puts the bundle back and leaves nothing behind.
mkdir -p "$T/needroot/Stuck.app"
user_run() { printf '%s\n' "$*" >> "$T/user_run.calls"; case "$*" in "/bin/mv -- "*) return 1 ;; esac; "$@"; }
FAKE_UID=0; trash_move "$T/needroot/Stuck.app" "$HOME/.Trash/Stuck.app.1" 2> /dev/null; rc=$?; FAKE_UID=""
# After the hand-over the stage is the user's: a user move that then fails is
# never answered by a put-back (root would rename whatever the user has put
# under that name), the item stays where it is and a line says where.
is "L2: a user move that fails after the hand-over reports failure and puts nothing back" \
   "$rc $(test -e "$T/needroot/Stuck.app" && echo back || echo not-back) $(find "$T/stage" -mindepth 2 -maxdepth 2 -name item | wc -l | tr -d ' ')" "1 not-back 1"
rm -rf "$T/stage"; mkdir -p "$T/stage"
# ... even when the user has swapped the staged item for something of their own.
mkdir -p "$T/needroot/Helper"; echo vendor > "$T/needroot/Helper/tool"
user_run() {
  printf '%s\n' "$*" >> "$T/user_run.calls"
  case "$*" in
    "/bin/mv -- $T/stage/"*) rm -rf "$3"; mkdir "$3"; echo planted > "$3/tool"; return 1 ;;
    "/bin/mv -- "*) return 1 ;;
  esac
  "$@"
}
FAKE_UID=0; out=$(trash_move "$T/needroot/Helper" "$HOME/.Trash/Helper.1" 2>&1); rc=$?; FAKE_UID=""
is "L2: what the user put in the handed-over stage is never renamed back into place" \
   "$rc $(test -e "$T/needroot/Helper" && echo "back:$(cat "$T/needroot/Helper/tool" 2>/dev/null)" || echo not-back)" "1 not-back"
says "L2: ... and the line says where the item was left" "$out" "it was left at $T/stage/install-apps-trash."
rm -rf "$T/stage"; mkdir -p "$T/stage"

# ── second review: what root's own move may touch and what it hands over ────
echo "== L2 root-move limits"
stages() { find "$T/stage" -mindepth 1 -maxdepth 1 | wc -l | tr -d ' '; }
# An item under the home that the user's own move refuses: the user decides
# when that move fails (a link in the path, an ACL), so root does nothing.
mkdir -p "$HOME/Library/Logs/Homey"; : > "$T/chown.calls"
FAKE_UID=0; trash_move "$HOME/Library/Logs/Homey" "$HOME/.Trash/Homey.1"; rc=$?; FAKE_UID=""
is "L2: root never moves an item under the home that the user's own move refused" \
   "$rc $(test -d "$HOME/Library/Logs/Homey" && echo there) $(stages) $(wc -l < "$T/chown.calls" | tr -d ' ')" "1 there 0 0"
# From here on the user's move fails only for $T/needroot, as for a root-owned bundle.
user_run() { printf '%s\n' "$*" >> "$T/user_run.calls"; case "$*" in "/bin/mv -- $T/needroot"*) return 1 ;; esac; "$@"; }
mkdir -p "$T/realdir/Victim.app"; ln -s "$T/realdir" "$T/needroot/linkdir"
FAKE_UID=0; trash_move "$T/needroot/linkdir/Victim.app" "$HOME/.Trash/Victim.app.1"; rc=$?; FAKE_UID=""
is "L2: a source reached through a linked directory is refused and stays" \
   "$rc $(test -d "$T/realdir/Victim.app" && echo there) $(stages) $(test -e "$HOME/.Trash/Victim.app.1" && echo trashed)" "1 there 0 "
ln -s "$T/realdir/Victim.app" "$T/needroot/Linked.app"
FAKE_UID=0; trash_move "$T/needroot/Linked.app" "$HOME/.Trash/Linked.app.1"; rc=$?; FAKE_UID=""
is "L2: a source that is itself a link is refused and stays a link" \
   "$rc $(test -L "$T/needroot/Linked.app" && echo link) $(test -d "$T/realdir/Victim.app" && echo there) $(stages)" "1 link there 0"
# chown -h stops at a symlink, not at a hard link: a staged item holding a file
# with a second name is never handed over.
mkdir -p "$T/needroot/Hardy.app"; echo secret > "$T/rootfile"; ln "$T/rootfile" "$T/needroot/Hardy.app/f"
: > "$T/chown.calls"
FAKE_UID=0; trash_move "$T/needroot/Hardy.app" "$HOME/.Trash/Hardy.app.1"; rc=$?; FAKE_UID=""
is "L2: an item holding a hard-linked file is refused, put back, and nothing is chowned" \
   "$rc $(test -f "$T/needroot/Hardy.app/f" && echo back) $(wc -l < "$T/chown.calls" | tr -d ' ') $(stages) $(test -e "$HOME/.Trash/Hardy.app.1" && echo trashed)" "1 back 0 0 "
# Only what root itself owns is handed over.
mkdir -p "$T/needroot/Mixed.app"; echo x > "$T/needroot/Mixed.app/f"; : > "$T/chown.calls"
FAKE_UID=0; IT_STAGE_UID=$((MY_UID + 1)) trash_move "$T/needroot/Mixed.app" "$HOME/.Trash/Mixed.app.1"; rc=$?; FAKE_UID=""
is "L2: an item not owned by root is refused, put back, and nothing is chowned" \
   "$rc $(test -f "$T/needroot/Mixed.app/f" && echo back) $(wc -l < "$T/chown.calls" | tr -d ' ') $(stages)" "1 back 0 0"
# The put-back of a refused item is rename(2): a link planted at the old name
# while the item was staged is replaced (a file) or refused (a directory),
# never followed. The plant happens inside the first ownership look, which is
# the only step between root's move and the put-back.
PLANT=""; mkdir -p "$T/elsewhere"
find() { if [ -n "$PLANT" ] && [ ! -e "$PLANT" ] && [ ! -L "$PLANT" ]; then ln -s "$T/elsewhere" "$PLANT"; fi; command find "$@"; }
echo prefs > "$T/needroot/thing.plist"; PLANT="$T/needroot/thing.plist"
FAKE_UID=0; IT_STAGE_UID=$((MY_UID + 1)) trash_move "$T/needroot/thing.plist" "$HOME/.Trash/thing.plist.1"; rc=$?; FAKE_UID=""
PLANTED="$PLANT"; PLANT=""
is "L2: a refused file put back over a planted link replaces the link, and nothing lands in its target" \
   "$rc $(test -L "$PLANTED" && echo link || cat "$PLANTED") $(find "$T/elsewhere" -mindepth 1 | wc -l | tr -d ' ') $(stages)" "1 prefs 0 0"
mkdir -p "$T/needroot/Swap.app"; echo x > "$T/needroot/Swap.app/f"; PLANT="$T/needroot/Swap.app"
FAKE_UID=0; out=$(IT_STAGE_UID=$((MY_UID + 1)) trash_move "$T/needroot/Swap.app" "$HOME/.Trash/Swap.app.1" 2>&1); rc=$?; FAKE_UID=""
PLANTED="$PLANT"; PLANT=""
is "L2: a refused bundle whose old name became a link is not moved into the link's target" \
   "$rc $(find "$T/elsewhere" -mindepth 1 | wc -l | tr -d ' ')" "1 0"
is "L2: ... it is either back under its own name or kept in root's stage, with a line naming where" \
   "$(if [ -d "$PLANTED" ] && [ ! -L "$PLANTED" ]; then echo back; elif [ -f "$(find "$T/stage" -mindepth 2 -maxdepth 2 -name item)/f" ]; then case "$out" in *"it is at $T/stage/install-apps-trash."*) echo staged-and-said ;; *) echo staged-silently ;; esac; else echo lost; fi)" "staged-and-said"
unset -f find
# Write bits for group and other come off before the second look, so the tree
# the chown walks is closed to everyone but its owner.
mkdir -p "$T/needroot/Loose.app/Open"; chmod 777 "$T/needroot/Loose.app/Open"; echo x > "$T/needroot/Loose.app/Open/f"
FAKE_UID=0; trash_move "$T/needroot/Loose.app" "$HOME/.Trash/Loose.app.1"; rc=$?; FAKE_UID=""
is "L2: a handed-over bundle reaches the Trash with no group or other write bit left in it" \
   "$rc $(find "$HOME/.Trash/Loose.app.1" -perm +022 | wc -l | tr -d ' ')" "0 0"
rm -rf "$T/stage"; mkdir -p "$T/stage"
user_run() { printf '%s\n' "$*" >> "$T/user_run.calls"; case "$*" in "/bin/mv -- $T/needroot"*) return 1 ;; esac; "$@"; }

# ── second review: system-wide cleanup only under the recorded bundle id ────
echo "== H2 recorded id"
cleanup_bundle_state() { printf '%s\n' "${4:-}" > "$T/sysok"; }
gate() {  # gate <recorded id> <unmanaged 0|1>: the system-ok flag uninstall_app passed on
  rm -rf "$APPS_ROOT/Gated.app" "$HOME/.Trash"/Gated.app.*; mkapp Gated org.example.gated; : > "$T/sysok"
  UNMANAGED_UNINSTALL="$2"; FAKE_UID=0
  uninstall_app Gated.app "$1" > /dev/null 2>&1
  FAKE_UID=""; UNMANAGED_UNINSTALL=0
  cat "$T/sysok"
}
is "H2: the record's id equal to the bundle's: system-wide state may be cleaned" "$(gate org.example.gated 0)" "1"
is "H2: a record with no id (written before ids were kept): left alone" "$(gate "" 0)" "0"
is "H2: a bundle whose id is not the recorded one (swapped under the name): left alone" "$(gate com.vendor.daemon 0)" "0"
is "H2: the unmanaged sweep never cleans system-wide state, whatever id it is handed" "$(gate org.example.gated 1)" "0"
cleanup_bundle_state() { :; }

# ── second review: the record's ids, and the stamp read ─────────────────────
echo "== records and stamps"
mkdir -p "$T/rec"
rec_path() { printf '%s\n' "$T/rec/${1//\//__}"; }
manifest_field() { :; }
lift record_installed; lift rec_appid
rm -rf "$APPS_ROOT"; mkapp Fresh org.example.fresh
RECORD_APPIDS=0 record_installed common/Fresh.dmg abc fp1 Fresh.app
is "records: a call that is not a fresh install writes no bundle id" "$(grep -c '^appid=' "$T/rec/common__Fresh.dmg")" "0"
RECORD_APPIDS=1 record_installed common/Fresh.dmg abc fp1 Fresh.app
is "records: the call after a real install records the id of the bundle it put in place" \
   "$(rec_appid "$T/rec/common__Fresh.dmg" Fresh.app)" "org.example.fresh"
# The bundle under the name changes afterwards; a re-record keeps the first id.
mkapp Fresh com.vendor.daemon
RECORD_APPIDS=0 record_installed common/Fresh.dmg abc fp2 Fresh.app
is "records: a later re-record keeps the recorded id, not the one on disk by then" \
   "$(rec_appid "$T/rec/common__Fresh.dmg" Fresh.app) $(grep -c '^appid=' "$T/rec/common__Fresh.dmg") $(grep -c '^fingerprint=fp2$' "$T/rec/common__Fresh.dmg")" "org.example.fresh 1 1"
is "records: no id is answered for an app the record does not name" "[$(rec_appid "$T/rec/common__Fresh.dmg" Other.app)]" "[]"
mkapp Odd 'bad id;rm'
RECORD_APPIDS=1 record_installed common/Odd.dmg abc fp1 Odd.app
is "records: an id that is not plain is never recorded" "$(grep -c '^appid=' "$T/rec/common__Odd.dmg")" "0"

has_local_bytes() { return 0; }
lift stamp_read "s#/usr/bin/sudo#$T/xbin/sudo#g"
mkdir -p "$T/cacheroot/.stamps"; printf 'fp-line\nsecond\n' > "$T/cacheroot/.stamps/common__A.dmg"
printf 'root-only\n' > "$T/rootsecret"; ln -s "$T/rootsecret" "$T/cacheroot/.stamps/common__L.dmg"
ROOT_STATE=1; HOME_OWNER="$MY_UID"; : > "$XCALLS"
is "stamps: a root run reads the first line only" "$(stamp_read "$T/cacheroot" common/A.dmg)" "fp-line"
says "stamps: ... with the owner's rights, not its own" "$(cat "$XCALLS")" "sudo -n -u #$MY_UID -- /bin/cat -- $T/cacheroot/.stamps/common__A.dmg"
: > "$XCALLS"
is "stamps: a link in the user's cache is not read" "[$(stamp_read "$T/cacheroot" common/L.dmg)] $(wc -l < "$XCALLS" | tr -d ' ')" "[] 0"
HOME_OWNER=""; : > "$XCALLS"
is "stamps: a root run that cannot name the owner reads nothing" "[$(stamp_read "$T/cacheroot" common/A.dmg)] $(wc -l < "$XCALLS" | tr -d ' ')" "[] 0"
HOME_OWNER="$MY_UID"; ROOT_STATE=0; : > "$XCALLS"
is "stamps: a run from the user's shell reads it directly" "$(stamp_read "$T/cacheroot" common/A.dmg) $(wc -l < "$XCALLS" | tr -d ' ')" "fp-line 0"
ROOT_STATE=1

# ── L1: hash a regular file, as the user, under a bound ─────────────────────
echo "== L1 hash"
user_run() { printf '%s\n' "$*" >> "$T/user_run.calls"; "$@"; }
cat > "$T/xbin/shasum-slow" <<'EOS'
#!/bin/sh
echo "slow $*" >> "$XCALLS"; sleep 20
EOS
cat > "$T/xbin/shasum-rec" <<'EOS'
#!/bin/sh
echo "shasum $* via=${VIA_SUDO:-direct}" >> "$XCALLS"; exec /usr/bin/shasum "$@"
EOS
chmod +x "$T/xbin/shasum-slow" "$T/xbin/shasum-rec"
SUDO="$T/xbin/sudo"
lift hash_file "s#/usr/bin/sudo#$SUDO#g; s#/usr/bin/shasum#$T/xbin/shasum-rec#g"
lift cached_sha "s#/usr/bin/sudo#$SUDO#g"
SHA_CACHE="$T/sha-cache"; : > "$SHA_CACHE"
mkdir -p "$T/cache"; printf 'installer bytes\n' > "$T/cache/A.dmg"
WANT="$(shasum -a 256 "$T/cache/A.dmg" | awk '{print $1}')"
ROOT_STATE=0
: > "$XCALLS"
is "L1: a regular file hashes to its sha256" "$(cached_sha "$T/cache/A.dmg")" "$WANT"
# A symlink to a file only root may read: refused, never hashed, never cached.
printf 'root only secret\n' > "$T/rootonly"
ln -s "$T/rootonly" "$T/cache/Link.dmg"
: > "$XCALLS"
out=$(cached_sha "$T/cache/Link.dmg"); rc=$?
is "L1: a symlink in the cache is refused and nothing is hashed" "$rc [$out] $(grep -c shasum "$XCALLS")" "1 [] 0"
is "L1: and its hash is not in the world-readable sha-cache" "$(grep -c "$(shasum -a 256 "$T/rootonly" | awk '{print $1}')" "$SHA_CACHE")" "0"
# Even with a cache row already present for the link's path.
printf '%s|%s|%s|%s\n' "$T/cache/Link.dmg" "$(stat -f %m "$T/cache/Link.dmg")" "$(stat -f %z "$T/cache/Link.dmg")" "$(printf 'f%.0s' {1..64})" >> "$SHA_CACHE"
out=$(cached_sha "$T/cache/Link.dmg"); rc=$?
is "L1: a cache row is not served for a symlink either" "$rc [$out]" "1 []"
# A FIFO planted in the cache returns at once (it used to hold the activation).
mkfifo "$T/cache/Pipe.dmg"
# (run_bounded kills the whole process group, so a reader stuck on the pipe
# does not outlive the test.)
run_bounded 5 bash -c "$(declare -f cached_sha hash_file bounded_capture _bounded_stop); ROOT_STATE=0; SHA_CACHE=$SHA_CACHE; cached_sha \"$T/cache/Pipe.dmg\"; echo \$? > $T/fifo.rc"
rcb=$?
if [ "$rcb" -eq 124 ]; then r=hung; else r="refused rc=$(cat "$T/fifo.rc" 2>/dev/null)"; fi
is "L1: a FIFO is refused without being opened" "$r" "refused rc=1"
# A root run reads with the owner's rights (sudo -u), and cannot without an owner.
ROOT_STATE=1; : > "$XCALLS"
out=$(hash_file "$T/cache/A.dmg"); is "L1: a root run still gets the right digest" "$out" "$WANT"
says "L1: ... read through sudo -u #uid, as the user" "$(cat "$XCALLS")" "sudo -n -u #$MY_UID -- $T/xbin/shasum-rec -a 256 -- $T/cache/A.dmg"
says "L1: ... and the digest tool ran under it, not directly" "$(cat "$XCALLS")" "via=1"
HOME_OWNER=""; : > "$XCALLS"
out=$(hash_file "$T/cache/A.dmg"); rc=$?
is "L1: a root run that cannot name the user hashes nothing" "$rc [$out] $(grep -c shasum "$XCALLS")" "1 [] 0"
HOME_OWNER="$MY_UID"
# The read is bounded.
lift hash_file "s#/usr/bin/sudo#$SUDO#g; s#/usr/bin/shasum#$T/xbin/shasum-slow#g"
start=$(date +%s); out=$(INSTALLER_HASH_TIMEOUT=1 hash_file "$T/cache/A.dmg"); rc=$?; el=$(( $(date +%s) - start ))
is "L1: a hash that does not finish is given up on after the bound" "$rc [$out] $([ "$el" -le 6 ] && echo prompt || echo "slow:${el}s")" "1 [] prompt"

printf '%s passed, %s failed\n' "$pass" "$fail"
[ "$fail" -eq 0 ]
