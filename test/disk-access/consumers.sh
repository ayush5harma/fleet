#!/usr/bin/env bash
# Everything that used to ask "has this terminal the whole Full Disk Access"
# asks scripts/lib/disk-access.sh instead: the switch's check
# (lib/activation-root.sh), `pending`, bootstrap's gate and status row, and
# `grant-fda`. Scratch HOME, paths.env and /Library stand-in (SC_DA_ROOT);
# `open` is a stub. Each case that expects silence has a control that does not.
#
# The DECOYS are what the retired probes read (Safari's bookmarks, the
# Messages database, a Mail folder), refused while the features that would
# need them are off: a consumer that went back to the old probe warns.
#
#   bash test/disk-access/consumers.sh
#   DA_SCRIPTS=<copy of scripts/> runs it against a copy (mutation checks).
# The ACT_* variables are read by the sourced libs.
# The literal ~ in the expected strings is what the report prints.
# shellcheck disable=SC2034,SC1090,SC2088
set -u
W="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
S="${DA_SCRIPTS:-$W/scripts}"
T="$(mktemp -d)"; trap 'chmod -R u+rwx "$T" 2>/dev/null; rm -rf "$T"' EXIT
PASS=0; FAIL=0
ok()  { PASS=$((PASS+1)); printf '  PASS  %s\n' "$1"; }
bad() { FAIL=$((FAIL+1)); printf '  FAIL  %s\n' "$1"; }
is()  { if [ "$2" = "$3" ]; then ok "$1"; else bad "$1 (want '$3', got '$2')"; fi; }
says(){ case "$2" in *"$3"*) ok "$1" ;; *) bad "$1 -- no '$3' in: $2" ;; esac; }
saysnt(){ case "$2" in *"$3"*) bad "$1 -- '$3' in: $2" ;; *) ok "$1" ;; esac; }
BASH_BIN="$(command -v bash)"

H="$T/home"; ROOT="$T/root"; ENVF="$T/paths.env"; BIN="$T/bin"; RS="$T/rootstate"
SAFARI="$H/Library/Containers/com.apple.Safari"
MSG="$H/Library/Messages"
TCC="$ROOT/Library/Application Support/com.apple.TCC/TCC.db"
mkdir -p "$BIN"
printf '#!/bin/sh\necho "$*" >> "%s/opened"\n' "$T" > "$BIN/open"; chmod +x "$BIN/open"

world() {
  chmod -R u+rwx "$T/home" "$T/root" 2>/dev/null
  rm -rf "$H" "$ROOT" "$RS" "$T/opened"
  mkdir -p "$SAFARI/Data/Library/Preferences" "$MSG/Attachments" "$H/Library/Safari" "$H/Library/Mail" "$RS"
  echo x > "$SAFARI/Data/Library/Preferences/com.apple.Safari.plist"
  echo x > "$MSG/chat.db"; echo x > "$H/Library/Safari/Bookmarks.plist"
}
decoys() { chmod 000 "$H/Library/Safari/Bookmarks.plist" "$MSG/chat.db" "$H/Library/Mail"; }
# penv <features off> [messages backup 0|1]
ALL_OFF="macosDefaults finderDefaults claudeCode claudeHive filing backups bootstrapCopy sshKeySync safariBridge wblock downloadsSweep"
penv() {
  {
    printf "SC_FEATURES_OFF='%s'\n" "${1:-$ALL_OFF}"
    printf "SC_HOST='testhost'\nSC_MESSAGES_BACKUP='%s'\nSC_SYSTEM_REPO='%s'\n" "${2:-0}" "$T/norepo"
    printf "SC_ICLOUD='%s'\nSC_MY_DRIVE='%s'\n" "$T/noicloud" "$T/nodrive"
  } > "$ENVF"
}
opened() { if [ -f "$T/opened" ]; then grep -c . "$T/opened"; else echo 0; fi; }

echo "================ 1. the switch's check (lib/activation-root.sh) ============="
# ACT_GUI_AS_USER stands in front of the command that opens the pane, so the
# stub records that command instead of running it. DA_ATTENDED=1 is exported to
# show the check says 0 itself: a switch is root's child.
printf '#!/bin/sh\necho "$*" >> "%s/opened"\n' "$T" > "$BIN/gui"; chmod +x "$BIN/gui"
fda() {
  ( set -eu -o pipefail
    export SC_PATHS_ENV="$ENVF" SC_DA_ROOT="$ROOT" DA_ATTENDED=1 DA_TIMEOUT=1
    ACT_ROOT_STATE="$RS" ACT_AS_USER="env HOME=$H" ACT_GUI_AS_USER="$BIN/gui"
    . "$S/lib/activation-steps.sh"; . "$S/lib/activation-root.sh"
    act_root_begin alice "$H" /unused
    act_run fda-check act_fda_check ) 2>&1
}
world; decoys; penv
is "nothing needed is refused (decoys are): silent" "$(fda)" ""
is "no pane" "$(opened)" "0"
world; penv "" 1
: > "$RS/fda-prompted"
is "everything readable, no whole grant: silent" "$(fda)" ""
is "and the once-only stamp is cleared" "$([ -e "$RS/fda-prompted" ] && echo yes || echo no)" "no"
rm -f "$SAFARI/Data/Library/Preferences/com.apple.Safari.plist"
mkfifo "$SAFARI/Data/Library/Preferences/com.apple.Safari.plist"
is "a switch does not open another app's container" "$(fda)" ""
chmod 000 "$MSG/chat.db"
out="$(fda)"
says "control: a refused location is named" "$out" "macOS refuses this terminal ~/Library/Messages --"
says "with the step it costs" "$out" "the Messages backup is not made"
saysnt "and nothing it did not ask" "$out" "Safari"
is "two lines" "$(printf '%s\n' "$out" | grep -c .)" "2"
is "the pane is opened once" "$(opened)" "1"
says "at the Full Disk Access pane" "$(cat "$T/opened")" "Privacy_AllFiles"
says "and names what the link is reported to open" "$out" "opened Privacy & Security"
fda >/dev/null; is "not again" "$(opened)" "1"
says "activation tells pending that nobody can answer" \
  "$(grep 'actRun "pending-report"' "$W/hosts/common/activation.nix")" "env DA_ATTENDED=0 bash"

echo "================ 2. pending ================================================"
pend() {  # pend [VAR=value]...
  env HOME="$H" SC_PATHS_ENV="$ENVF" SC_DA_ROOT="$ROOT" PATH="/usr/bin:/bin:/usr/sbin:/sbin" DA_ATTENDED=1 \
    PENDING_APPS_ROOT="$T/apps" PENDING_SECURITY_BIN="/usr/bin/false" \
    PENDING_AGENTIC_SCREENS_APP="$T/absent.app" PENDING_TCC_DB="$T/absent.db" \
    PENDING_AGENT_SCREEN_VERDICT="$T/absent.tsv" PENDING_AGENTIC_SCREENS_RESULT="$T/absent.result" \
    PENDING_TAILSCALED_PLIST="$T/absent.plist" "$@" "$BASH_BIN" "$S/pending-setup.sh" 2>&1
}
world; decoys; penv
out="$(pend)"
says "pending ran" "$out" "gh auth login"
saysnt "decoys refused, nothing needed: no access item" "$out" "macOS refuses"
saysnt "and no Full Disk Access item" "$out" "Full Disk Access not granted"
world; penv; chmod 000 "$SAFARI"
out="$(pend)"
says "control: refused Safari container, an item" "$out" "macOS refuses this terminal ~/Library/Containers/com.apple.Safari"
says "naming the skipped step" "$out" "Safari settings"
says "with grant-fda as the remedy" "$out" '$ grant-fda'
world; penv
out="$(pend)"
saysnt "all readable, no whole grant: no item" "$out" "macOS refuses"
saysnt "and nothing left unchecked" "$out" "not checked"
chmod 000 "$SAFARI"
out="$(pend DA_ATTENDED=0)"
says "unattended: listed as not checked" "$out" "Protected folders not checked from here: ~/Library/Containers/com.apple.Safari"
saysnt "unattended: not called refused" "$out" "macOS refuses"

echo "================ 3. bootstrap =============================================="
BS="$S/bootstrap.sh"
block() { sed -n '/^# BEGIN disk-access whole grant/,/^# END disk-access whole grant/p' "$1"; }
is "bootstrap's whole-grant probe is the library's, byte for byte" "$(block "$BS")" "$(block "$S/lib/disk-access.sh")"
says "and the block is not empty" "$(block "$BS")" "da_full_grant()"
lift() {
  awk -v f="$1() {" 'index($0, f) == 1 { p = 1; print; if ($0 !~ /\{[[:space:]]*(#.*)?$/) exit; next }
                     p { print } p && /^}/ { exit }' "$BS"
}
CO="$T/checkout"; mkdir -p "$CO/scripts"; ln -s "$S/lib" "$CO/scripts/lib"
GATE="$T/gate.sh"
{
  echo 'say() { printf "%s\n" "$*"; }; hdr() { :; }; ok() { printf "[done] %s\n" "$*"; }'
  echo 'open() { echo "open $*" >> "'"$T"'/opened"; }; sleep() { eval "${ON_SLEEP:-:}"; }'
  echo "REPO='$CO'; HANDOVER_WAIT=0"
  echo 'STATUS_PATHS_ENV="${GATE_ENV:-/nonexistent}"'
  block "$BS"
  grep '^have_fda()' "$BS"
  lift disk_access_ready; lift step_fda
  echo 'step_fda; echo PASSED-THE-GATE'
} > "$GATE"
gate() {  # gate <paths.env> [VAR=value]...
  local e="$1"; shift
  env HOME="$H" SC_DA_ROOT="$ROOT" GATE_ENV="$e" DA_ATTENDED=1 "$@" /bin/bash "$GATE" 2>&1
}
world; penv
out="$(gate /nonexistent)"
saysnt "before a first switch (no paths.env): the whole grant, however readable" "$out" "PASSED-THE-GATE"
says "and the pane is opened" "$(cat "$T/opened")" "Privacy_AllFiles"
mkdir -p "$(dirname "$TCC")"; echo x > "$TCC"
says "with the whole grant it passes" "$(gate /nonexistent)" "PASSED-THE-GATE"
world; penv
says "after a switch: every needed location readable passes without the whole grant" "$(gate "$ENVF")" "PASSED-THE-GATE"
chmod 000 "$SAFARI"
saysnt "control: one refused does not pass" "$(gate "$ENVF")" "PASSED-THE-GATE"
world; penv "finderDefaults claudeCode claudeHive filing backups bootstrapCopy sshKeySync safariBridge wblock"
saysnt "a Mac that writes Reduce Motion still needs the whole grant" "$(gate "$ENVF")" "PASSED-THE-GATE"
world; penv
saysnt "unattended: unopened folders are not ready" "$(gate "$ENVF" BOOTSTRAP_UNATTENDED=1)" "PASSED-THE-GATE"
# The wait asks only for the whole grant: the folders were asked once before it.
sed -i.bak 's/HANDOVER_WAIT=0/HANDOVER_WAIT=6/' "$GATE"
world; penv; chmod 000 "$SAFARI"
saysnt "the wait loop does not ask the folders again" "$(gate "$ENVF" ON_SLEEP="chmod 755 '$SAFARI'")" "PASSED-THE-GATE"
world; penv; chmod 000 "$SAFARI"
says "control: the whole grant arriving in the wait passes" \
  "$(gate "$ENVF" ON_SLEEP="mkdir -p '${TCC%/*}' && echo x > '$TCC'")" "PASSED-THE-GATE"

# The status row, from the whole script.
REPO_DIR="$(sed -n 's/^REPO_DIR="\(.*\)"$/\1/p' "$BS")"
status() {  # status <paths.env> [VAR=value]...
  local e="$1"; shift
  env HOME="$H" USER="$(id -un)" SC_DA_ROOT="$ROOT" BOOTSTRAP_PATHS_ENV="$e" DA_ATTENDED=1 \
    BOOTSTRAP_NETBIRD_APP="$T/absent.app" BOOTSTRAP_AS_APP="$T/absent.app" \
    BOOTSTRAP_TAILSCALED_PLIST="$T/absent.plist" "$@" /bin/bash "$BS" --status </dev/null 2>&1
}
status_world() {
  world; mkdir -p "$H/.local/bin" "$H/$REPO_DIR/scripts"; ln -s "$S/lib" "$H/$REPO_DIR/scripts/lib"
  local t; for t in gh gcloud netbird; do printf '#!/bin/sh\nexit 1\n' > "$H/.local/bin/$t"; chmod +x "$H/.local/bin/$t"; done
}
status_world; penv
says "--status: readable locations are done" "$(status "$ENVF" | grep 'Full Disk Access')" "[done]"
chmod 000 "$SAFARI"
row="$(status "$ENVF" | grep 'Full Disk Access')"
says "--status: control, a refused one is not" "$row" "[    ]"
says "--status: and says Reduce Motion needs the whole grant" "$row" "Reduce Motion needs the whole grant"

echo "================ 4. grant-fda =============================================="
gf() {
  env HOME="$H" SC_PATHS_ENV="$ENVF" SC_DA_ROOT="$ROOT" TERM_PROGRAM=Apple_Terminal \
    PATH="$BIN:/usr/bin:/bin" DA_ATTENDED="${DA_ATTENDED-1}" /bin/bash "$S/grant-fda.sh" "$@" 2>&1
}
world; penv "finderDefaults claudeCode claudeHive filing backups bootstrapCopy sshKeySync safariBridge wblock"
out="$(gf)"; rc=$?
is "exit 0" "$rc" "0"
says "lists Safari" "$out" "~/Library/Containers/com.apple.Safari "
says "lists TextEdit (macosDefaults is on)" "$out" "~/Library/Containers/com.apple.TextEdit "
saysnt "not the Notification Center (finderDefaults off)" "$out" "notificationcenterui"
saysnt "not Messages (the backup is off)" "$out" "Library/Messages"
saysnt "not Mail, which nothing uses" "$out" "Library/Mail"
saysnt "not Safari's own folder, which nothing reads" "$out" "Library/Safari "
says "the folder choice" "$out" "Choose Folder"
says "as a report, not a fact" "$out" "is reported to let you grant only these"
says "and the fallback" "$out" "If a folder grant does not work, grant the whole of Full Disk Access"
says "macOS quits the terminal" "$out" "macOS quits the terminal when its grant changes"
says "a folder that is not there is to be skipped" "$(printf '%s\n' "$out" | grep TextEdit)" "not there yet: skip it"
saysnt "one that is there is not" "$(printf '%s\n' "$out" | grep com.apple.Safari)" "skip it"
says "Reduce Motion needs the whole grant" "$out" "Reduce Motion needs the whole grant"
says "names the terminal" "$out" "Terminal"
says "opens the pane" "$(cat "$T/opened")" "Privacy_AllFiles"
rm -f "$T/opened"
out="$(gf --check)"; rc=$?
is "--check: nothing refused exits 0" "$rc" "0"
says "--check: a line per location" "$out" "readable"
says "--check: Reduce Motion cannot be told" "$out" "cannot tell"
says "--check: and needs the whole grant, as --status says" "$out" "Reduce Motion needs the whole grant"
is "--check opens nothing" "$(opened)" "0"
chmod 000 "$SAFARI"
out="$(gf --check)"; rc=$?
is "--check: something refused exits 1" "$rc" "1"
says "--check: and says which" "$(printf '%s\n' "$out" | grep refused)" "com.apple.Safari"
out="$(DA_ATTENDED=0 gf --check)"; rc=$?
says "--check with nobody there: not checked" "$(printf '%s\n' "$out" | grep com.apple.Safari)" "not checked"
is "and not a refusal" "$rc" "0"
world; penv "safariSettings $ALL_OFF"
out="$(gf --check)"; rc=$?
is "nothing enabled needs anything: exit 0" "$rc" "0"
says "and it says so" "$out" "no protected folder"
gf --nonsense >/dev/null; is "an unknown argument is refused" "$?" "2"

echo "================ 5. the privacy database, only read to report status ========"
# Without the whole grant macOS refuses the read; a database that does not
# answer is unknown, never "not granted".
world; penv "macosDefaults"; mkdir -p "$H/.local/bin"
ln -s "$S/claude-tcc.sh" "$H/.local/bin/claude-tcc"
printf 'not a database\n' > "$T/garbage.db"
tcc() { env HOME="$H" CLAUDE_TCC_DB="$1" CLAUDE_TCC_ROOT="$T/claude-root" CLAUDE_TCC_NO_OPEN=1 /bin/bash "$S/claude-tcc.sh" status "${@:2}" 2>&1; }
saysnt "claude-tcc --porcelain: no missing grant from an unreadable database" "$(tcc "$T/garbage.db" --porcelain)" "missing"
says "claude-tcc status says it cannot tell" "$(tcc "$T/garbage.db")" "cannot tell without the full grant"
/usr/bin/sqlite3 "$T/empty.db" "CREATE TABLE access (service TEXT, client TEXT, client_type INTEGER, auth_value INTEGER);"
says "control: a readable database with no rows is missing grants" "$(tcc "$T/empty.db" --porcelain)" "missing"
saysnt "pending: no privacy-grant item from it" \
  "$(pend CLAUDE_TCC_DB="$T/garbage.db" CLAUDE_TCC_ROOT="$T/claude-root")" "privacy grant"
says "control: from the empty database there is one" \
  "$(pend CLAUDE_TCC_DB="$T/empty.db" CLAUDE_TCC_ROOT="$T/claude-root")" "privacy grant"

printf '%d passed, %d failed\n' "$PASS" "$FAIL"
[ "$FAIL" = 0 ]
