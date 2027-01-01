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
# Warnings name a folder by the table's label; only the grant-fda guide prints
# paths.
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
# Safari is refused without a dialog, so a switch asks: the old probe warned.
chmod 000 "$SAFARI"
out="$(fda)"
says "a switch with no grant says Safari's settings are skipped" "$out" "WARNING: macOS refuses Safari -- skipped: Safari settings are not applied."
is "two lines" "$(printf '%s\n' "$out" | grep -c .)" "2"
is "the pane is opened once" "$(opened)" "1"
says "at the Full Disk Access pane" "$(cat "$T/opened")" "Privacy_AllFiles"
says "and names what the link is reported to open" "$out" "opened Privacy & Security"
fda >/dev/null; is "not again" "$(opened)" "1"
saysnt "nothing held back here" "$out" "not checked"
# The line that names the cause. It was indented, which nix-switch hides
# without --verbose: the refusals reached the screen and their reason did not.
hint="$(printf '%s\n' "$out" | grep 'tmux pane')"
says "the refusal says a pane is not the terminal" "$hint" "In a tmux pane a grant to the terminal does not reach the switch"
says "and sends the reader to grant-fda" "$hint" "run grant-fda in the pane"
world; penv "" 1; chmod 000 "$MSG/chat.db"
out="$(fda)"
says "a refused location is named by its label" "$out" "macOS refuses Messages -- skipped: the Messages backup is not made."
saysnt "and nothing readable is" "$out" "Safari"
saysnt "never by its path" "$out" "$H"

# What macOS can ask about is not opened by a switch: one plain line.
ASK_ON="macosDefaults claudeCode claudeHive filing backups bootstrapCopy sshKeySync safariBridge wblock downloadsSweep"
WDIR="$H/Library/Containers/com.apple.notificationcenterui/Data/Library/Preferences"
world; penv "$ASK_ON"; mkdir -p "$WDIR"; chmod 000 "$WDIR"
out="$(fda)"
is "a held-back folder: one line" "$out" 'Protected folders not checked from this switch: 1. `grant-fda --check` in a terminal lists them.'
is "no pane for it" "$(opened)" "0"
# What the summary makes of each line: nix-switch.sh's render_line, lifted.
render() {
  local line="$1"
  ( eval "$(awk '/^render_line\(\) \{/ { p = 1 } p { print } p && /^}/ { exit }' "$S/nix-switch.sh")"
    VERBOSE=0; LIVE=0; D=""; R=""; RD=""; Y=""
    out() { echo shown; }; warn_note() { echo counted; }; track_line() { :; }; stage_line() { :; }
    render_line "$line" 3>/dev/null )
}
is "it is shown and not counted as a warning" "$(render "$out")" "shown"
is "the line that names a pane is shown too, and not counted" "$(render "$hint")" "shown"
is "control: an indented line is hidden" "$(render "    $hint")" ""
mkdir -p "$(dirname "$TCC")"; echo x > "$TCC"
is "with the whole grant: nothing" "$(fda)" ""
world; penv "$ASK_ON" 1; mkdir -p "$WDIR"; chmod 000 "$SAFARI"
out="$(fda)"
is "a refusal and a held-back folder: three lines" "$(printf '%s\n' "$out" | grep -c .)" "3"
is "the refusal is counted" "$(render "$(printf '%s\n' "$out" | grep WARNING)")" "counted
shown"
says "control: render reaches the warning" "$out" "WARNING"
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
says "control: refused Safari container, an item" "$out" "macOS refuses this terminal Safari -- skipped:"
says "naming the skipped step" "$out" "Safari settings"
says "with grant-fda as the remedy" "$out" '$ grant-fda'
saysnt "not by its path" "$out" "Library/Containers/com.apple.Safari"
world; penv
out="$(pend)"
saysnt "all readable, no whole grant: no item" "$out" "macOS refuses"
saysnt "and nothing left unchecked" "$out" "not checked"
# The cloud folder's path holds the account's address, and these lines are logged.
world; penv "finderDefaults claudeHive filing backups bootstrapCopy sshKeySync safariBridge wblock downloadsSweep"
CLOUD="$T/GoogleDrive-owner@example.com/My Drive"; mkdir -p "$CLOUD"
printf "SC_MY_DRIVE='%s'\n" "$CLOUD" >> "$ENVF"; chmod 000 "$CLOUD"
out="$(pend | grep 'refuses')"
says "a refused cloud folder is named by its label" "$out" "macOS refuses this terminal Google Drive -- skipped:"
saysnt "never by its path" "$out" "owner@example.com"
chmod 755 "$CLOUD"
world; penv "macosDefaults claudeCode claudeHive filing backups bootstrapCopy sshKeySync safariBridge wblock downloadsSweep"
chmod 000 "$SAFARI"
out="$(pend DA_ATTENDED=0)"
says "unattended: what macOS can ask about is listed as not checked" "$out" "Protected folders not checked from here: desktop widgets"
says "unattended: a silent refusal is still found" "$out" "macOS refuses this terminal Safari"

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
world; penv "macosDefaults claudeCode claudeHive filing backups bootstrapCopy sshKeySync safariBridge wblock downloadsSweep"
says "control: attended, the same world passes" "$(gate "$ENVF")" "PASSED-THE-GATE"
saysnt "unattended: unopened folders are not ready" "$(gate "$ENVF" BOOTSTRAP_UNATTENDED=1)" "PASSED-THE-GATE"
# The wait asks only for the whole grant: the folders were asked once before it.
sed -i.bak 's/HANDOVER_WAIT=0/HANDOVER_WAIT=6/' "$GATE"
world; penv; chmod 000 "$SAFARI"
saysnt "the wait loop does not ask the folders again" "$(gate "$ENVF" ON_SLEEP="chmod 755 '$SAFARI'")" "PASSED-THE-GATE"
world; penv; chmod 000 "$SAFARI"
says "control: the whole grant arriving in the wait passes" \
  "$(gate "$ENVF" ON_SLEEP="mkdir -p '${TCC%/*}' && echo x > '$TCC'")" "PASSED-THE-GATE"

# The owner's route asks before the gate (2027-01-01). Until then a person
# who wanted to give the terminal only folders, or nothing, could not get past
# this step: the run waited for the whole grant and then stopped.
ASKG="$T/asked.sh"
asked_file() {  # asked_file <the step to run>
  {
    echo 'say() { printf "%s\n" "$*"; }; hdr() { :; }; ok() { printf "[done] %s\n" "$*"; }; todo() { printf "[todo] %s\n" "$*"; }'
    echo 'open() { echo "open $*" >> "'"$T"'/opened"; }; sleep() { :; }'
    echo "REPO='$CO'; HANDOVER_WAIT=0"
    echo 'STATUS_PATHS_ENV="${GATE_ENV:-/nonexistent}"'
    block "$BS"
    grep '^have_fda()' "$BS"
    sed -n '/^ask()/,/^}/p' "$BS"
    lift disk_access_ready; lift step_fda; lift fda_todo; lift fda_left; lift fda_question
    lift choices_given; lift step_new_fda
    echo "$1; echo PASSED-THE-GATE"
  } > "$ASKG"
}
asked() {  # asked <answer typed> <paths.env> [VAR=value]...
  local a="$1" e="$2"; shift 2
  printf '%s\n' "$a" | env -u BOOTSTRAP_PRESET -u BOOTSTRAP_ENABLE -u BOOTSTRAP_DISABLE -u BOOTSTRAP_SKIP_APPS -u BOOTSTRAP_UNATTENDED \
    HOME="$H" SC_DA_ROOT="$ROOT" GATE_ENV="$e" DA_ATTENDED=1 "$@" /bin/bash "$ASKG" 2>&1
}
asked_file 'step_fda ask'
for f in ask fda_todo fda_left fda_question step_new_fda; do
  grep -q "^$f()" "$ASKG" && ok "lifted $f" || bad "lifted $f"
done
world; penv
out="$(asked n /nonexistent)"
says "asked, and no carries on" "$out" "PASSED-THE-GATE"
says "no: what waits is said" "$out" "[todo] not granted"
is "no: the pane is not opened" "$(opened)" "0"
says "the question says how to give only folders" "$out" "grant-fda"
world; penv
out="$(asked y /nonexistent)"
saysnt "yes: the gate is what it was" "$out" "PASSED-THE-GATE"
says "yes: the pane is opened" "$(cat "$T/opened" 2>/dev/null)" "Privacy_AllFiles"
world; penv
saysnt "Return is yes, as every question here" "$(asked "" /nonexistent)" "PASSED-THE-GATE"
world; penv; mkdir -p "$(dirname "$TCC")"; echo x > "$TCC"
out="$(asked n /nonexistent)"
saysnt "with the whole grant nothing is asked" "$out" "Grant it now"
says "and it passes" "$out" "PASSED-THE-GATE"
world; penv
out="$(asked n "$ENVF")"
saysnt "after a switch, with every needed folder readable, nothing is asked" "$out" "Grant it now"
says "and it says which it found" "$out" "[done] the folders this Mac's features need are readable"
world; penv; chmod 000 "$SAFARI"
out="$(asked n "$ENVF")"
says "control: one refused folder and it asks again" "$out" "Grant it now"
# The VM proof runs this route unattended and a person grants at the guest's
# window: there the step stays a wait, never a question answered no.
world; penv
out="$(asked n /nonexistent BOOTSTRAP_UNATTENDED=1)"
saysnt "unattended: no question" "$out" "Grant it now"
saysnt "unattended: the wait stands" "$out" "PASSED-THE-GATE"
says "unattended: the pane is opened" "$(cat "$T/opened" 2>/dev/null)" "Privacy_AllFiles"
# The run itself cannot be driven here (it needs a terminal and changes the
# Mac), so the one thing checked by reading is which step it calls.
is "the run calls the step that asks, not the bare gate" \
  "$(grep -c '^step_fda ask$' "$BS") $(grep -c '^step_fda$' "$BS")" "1 0"
# One survey of the folders a run, whatever the answer: each read of a folder
# macOS guards can raise its dialog, and a second survey that disagreed with
# the first would send a run that was asked nothing into the wait.
CNT="$T/counted"; mkdir -p "$CNT/scripts/lib"
printf '#!/bin/bash
echo survey >> "%s/surveys"
exit 1
' "$T" > "$CNT/scripts/lib/disk-access.sh"
sed -i.bak "s|^REPO='$CO'|REPO='$CNT'|" "$ASKG"
grep -q "^REPO='$CNT'" "$ASKG" && ok "the counting library is in place" || bad "the counting library is in place"
surveys() { if [ -f "$T/surveys" ]; then grep -c . "$T/surveys"; else echo 0; fi; }
world; penv; rm -f "$T/surveys"; asked n "$ENVF" >/dev/null
is "no: the folders were surveyed once" "$(surveys)" "1"
world; penv; rm -f "$T/surveys"; asked y "$ENVF" >/dev/null
is "yes: the folders were surveyed once" "$(surveys)" "1"
rm -f "$T/surveys"
# A Mac of your own: the same words, and its three ways out are unchanged.
asked_file step_new_fda
world; penv
out="$(asked n /nonexistent BOOTSTRAP_UNATTENDED=1)"
says "a new Mac, unattended: carries on" "$out" "PASSED-THE-GATE"
says "a new Mac, unattended: what waits is said" "$out" "[todo] not granted"
saysnt "a new Mac, unattended: no question" "$out" "Grant it now"
world; penv
out="$(asked n /nonexistent BOOTSTRAP_PRESET=minimal)"
says "a new Mac with its choices given: carries on" "$out" "[todo] not granted"
saysnt "a new Mac with its choices given: no question" "$out" "Grant it now"
world; penv
out="$(asked n /nonexistent)"
saysnt "a new Mac with no terminal and no choices: the gate" "$out" "PASSED-THE-GATE"
world; penv
says "a new Mac after a switch with readable folders: done" "$(asked n "$ENVF")" "[done] granted"
# At a terminal the question is put. An answer cannot be typed into a
# pseudo-terminal from a pipe reliably (2027-01-01: the line was consumed
# before the read and the read saw end of input), so the case is end of
# input itself, which `ask` takes as no.
if [ -x /usr/bin/script ]; then
  world; penv
  out="$(env -u BOOTSTRAP_PRESET -u BOOTSTRAP_ENABLE -u BOOTSTRAP_DISABLE -u BOOTSTRAP_SKIP_APPS -u BOOTSTRAP_UNATTENDED \
    HOME="$H" SC_DA_ROOT="$ROOT" GATE_ENV=/nonexistent DA_ATTENDED=1 /usr/bin/script -q /dev/null /bin/bash "$ASKG" </dev/null 2>&1 | tr -d '\r')"
  says "a new Mac at a terminal: the question is put" "$out" "Grant it now?"
  says "a new Mac at a terminal: end of input is a no, and the run carries on" "$out" "PASSED-THE-GATE"
  is "a new Mac at a terminal: no pane for a no" "$(opened)" "0"
else
  echo "  SKIP  no /usr/bin/script: the new Mac's question at a terminal is not run"
fi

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
# The lookup of fleet's tree stays inside disk_access_ready. A fork whose
# clone was deleted is cloned again later in the same run, and a FLEET left on
# the tree of the last switch would then be kept by find_fleet, so the run
# would switch with the old script instead of the clone's own (review,
# 2027-01-01). It is also offline: --status asks this and must evaluate nothing.
LOOK="$T/lookup.sh"; GONE="$T/fork-gone"; mkdir -p "$GONE" "$T/store/scripts"
: > "$T/store/scripts/nix-switch.sh"; [ -e "$T/store/scripts/lib" ] || ln -s "$S/lib" "$T/store/scripts/lib"
{
  echo "REPO='$GONE'; FLEET=''"
  echo 'STATUS_PATHS_ENV="$GATE_ENV"'
  echo 'have_nix() { echo EVALUATED; return 1; }; nix_bin() { echo EVALUATED >&2; echo false; }; jq_c() { :; }'
  block "$BS"
  grep '^have_fda()' "$BS"; grep '^declared()' "$BS"; grep '^fleet_has()' "$BS"
  lift find_fleet; lift disk_access_ready
  echo 'disk_access_ready; echo "rc=$? FLEET=[$FLEET]"'
} > "$LOOK"
look() { env -u BOOTSTRAP_UNATTENDED HOME="$H" SC_DA_ROOT="$ROOT" GATE_ENV="$1" DA_ATTENDED=1 /bin/bash "$LOOK" 2>&1; }
grep -q '^find_fleet()' "$LOOK" && grep -q '^declared()' "$LOOK" && ok "lifted the lookup" || bad "lifted the lookup"
world; penv
grep -v '^SC_SYSTEM_REPO=' "$ENVF" > "$ENVF.new" && mv "$ENVF.new" "$ENVF"
printf "SC_SYSTEM_REPO='%s'\nSC_SCRIPTS_DIR='%s/store/scripts'\n" "$GONE" "$T" >> "$ENVF"
is "the declared tree answers, and FLEET is left as it was" "$(look "$ENVF")" "rc=0 FLEET=[]"
grep -v '^SC_SCRIPTS_DIR=' "$ENVF" > "$ENVF.new" && mv "$ENVF.new" "$ENVF"
is "no declared tree: not ready, and nothing is evaluated for it" "$(look "$ENVF")" "rc=1 FLEET=[]"

# A flake of the owner's own has no scripts folder, so the library is read
# from fleet's tree, the one the last switch declared. Until 2027-01-01 the
# row was never done there without the whole grant, whatever was readable.
own_world() {
  world; mkdir -p "$H/.local/bin" "$H/$REPO_DIR" "$T/store/scripts"
  printf '{ }\n' > "$H/$REPO_DIR/flake.nix"
  : > "$T/store/scripts/nix-switch.sh"
  [ -e "$T/store/scripts/lib" ] || ln -s "$S/lib" "$T/store/scripts/lib"
  printf '{ "apps": {} }\n' > "$T/store/app-sources.json"
  local t; for t in gh gcloud netbird claude-tcc security; do printf '#!/bin/sh\nexit 1\n' > "$H/.local/bin/$t"; chmod +x "$H/.local/bin/$t"; done
  # First on the script's PATH, so the nix of the Mac the suite runs on is
  # never reached and every call is seen.
  : > "$T/nix.calls"
  printf '#!/bin/sh\necho "nix $*" >> "%s/nix.calls"\nexit 1\n' "$T" > "$H/.local/bin/nix"; chmod +x "$H/.local/bin/nix"
}
own_env() {  # penv, as a switch that built this flake from that tree wrote it
  penv
  grep -v '^SC_SYSTEM_REPO=' "$ENVF" > "$ENVF.new" && mv "$ENVF.new" "$ENVF"
  printf "SC_SYSTEM_REPO='%s'\nSC_SCRIPTS_DIR='%s/store/scripts'\n" "$H/$REPO_DIR" "$T" >> "$ENVF"
}
own_world; own_env
says "--status, a flake of one's own: readable locations are done" "$(status "$ENVF" | grep 'Full Disk Access')" "[done]"
chmod 000 "$SAFARI"
says "--status, a flake of one's own: control, a refused one is not" "$(status "$ENVF" | grep 'Full Disk Access')" "[    ]"
own_world; own_env
grep -v '^SC_SCRIPTS_DIR=' "$ENVF" > "$ENVF.new" && mv "$ENVF.new" "$ENVF"
says "--status, a flake of one's own: control, no declared tree and it is not done" "$(status "$ENVF" | grep 'Full Disk Access')" "[    ]"
is "--status, a flake of one's own: no flake was evaluated to find out" "$(grep -c 'flake ' "$T/nix.calls")" "0"

echo "================ 4. grant-fda =============================================="
# -u: the suite may itself be run from a pane, on a Mac with identity apps.
gf() {
  env -u TMUX -u SC_IDENTITIES_SRC -u SC_IDENTITY_APP_ROOT \
    HOME="$H" SC_PATHS_ENV="$ENVF" SC_DA_ROOT="$ROOT" TERM_PROGRAM=Apple_Terminal \
    PATH="$BIN:/usr/bin:/bin" DA_ATTENDED="${DA_ATTENDED-1}" /bin/bash "$S/grant-fda.sh" "$@" 2>&1
}
# gfp [VAR=value]...: the guide as a tmux pane gets it.
gfp() {
  env -u SC_IDENTITIES_SRC -u SC_IDENTITY_APP_ROOT \
    HOME="$H" SC_PATHS_ENV="$ENVF" SC_DA_ROOT="$ROOT" TERM_PROGRAM=tmux TMUX="$T/tmux-sock,1,0" \
    PATH="$BIN:/usr/bin:/bin" DA_ATTENDED=1 "$@" /bin/bash "$S/grant-fda.sh" 2>&1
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
saysnt "outside tmux: no word about a pane" "$out" "tmux"
says "opens the pane" "$(cat "$T/opened")" "Privacy_AllFiles"
rm -f "$T/opened"
# In a pane the terminal is the wrong app to name: macOS holds tmux answerable.
# The guide used to say "enable the real terminal", which changes nothing there.
out="$(gfp)"; rc=$?
is "in a pane: exit 0" "$rc" "0"
says "in a pane: says the terminal's grant does not reach it" "$out" "a grant to the terminal does not reach a command"
saysnt "in a pane: no longer sends the reader to the terminal's switch" "$out" "enable the real terminal"
says "in a pane, no tmux app: the plain shell" "$out" "detach (prefix, d) and run nix-switch from the plain shell"
says "in a pane, no tmux app: or the toggle that makes one" "$out" "sc.features.identities = true"
says "in a pane, no tmux app: the folders are still listed" "$out" "~/Library/Containers/com.apple.Safari "
says "in a pane, no tmux app: the check belongs to the shell of the switch" "$out" "in the shell the switch will be typed in: grant-fda --check"
out="$(env -u TMUX HOME="$H" SC_PATHS_ENV="$ENVF" SC_DA_ROOT="$ROOT" TERM_PROGRAM=tmux PATH="$BIN:/usr/bin:/bin" DA_ATTENDED=1 /bin/bash "$S/grant-fda.sh" 2>&1)"
says "TERM_PROGRAM alone says pane (TMUX scrubbed)" "$out" "This shell is a tmux pane."
# A tmux app declared (sc.features.identities) and not installed, then installed.
IDS="$T/identities"; APPS="$T/fleet-apps"; mkdir -p "$IDS" "$APPS"
printf 'tmux\torg.example.tmux\t-\ttmux pane\n' > "$IDS/identities.tsv"
out="$(gfp SC_IDENTITIES_SRC="$IDS" SC_IDENTITY_APP_ROOT="$APPS")"
says "declared, not installed: the plain shell meanwhile" "$out" "detach (prefix, d)"
says "declared, not installed: says the app is coming" "$out" "it is not installed yet"
saysnt "declared, not installed: does not ask for a toggle that is on" "$out" "sc.features.identities = true"
saysnt "declared, not installed: the app is not named as the thing to allow" "$out" "Grant the tmux app"
mkdir -p "$APPS/tmux pane.app"
out="$(gfp SC_IDENTITIES_SRC="$IDS" SC_IDENTITY_APP_ROOT="$APPS")"
says "installed: the tmux app is what to allow" "$out" "Grant the tmux app ($APPS/tmux pane.app) access"
says "installed: points at privacy grant" "$out" "privacy grant tmux --open"
says "installed: a running server moves only at its next start" "$out" "until it next starts"
saysnt "installed: no detour through the plain shell" "$out" "detach (prefix, d)"
saysnt "installed: nothing about quitting the terminal" "$out" "macOS quits the terminal"
rm -f "$T/opened"
# 0 proved, 1 refused, 2 could not be told. Reduce Motion (macosDefaults is on
# here) is the last kind without the whole grant.
out="$(gf --check)"; rc=$?
is "--check: something cannot be told exits 2" "$rc" "2"
says "--check: a line per location" "$out" "readable    Safari"
says "--check: Reduce Motion cannot be told" "$out" "cannot tell Reduce Motion"
says "--check: and needs the whole grant, as --status says" "$out" "Reduce Motion needs the whole grant"
says "--check: and says which and why" "$out" "Could not be told: Reduce Motion"
is "--check opens nothing" "$(opened)" "0"
chmod 000 "$SAFARI"
out="$(gf --check)"; rc=$?
is "--check: something refused exits 1" "$rc" "1"
says "--check: and says which" "$(printf '%s\n' "$out" | grep '^  refused')" "Safari"
out="$(DA_ATTENDED=0 gf --check)"; rc=$?
is "--check with nobody there: a silent refusal is still found" "$rc" "1"
mkdir -p "$(dirname "$TCC")"; echo x > "$TCC"
out="$(gf --check)"; rc=$?
is "--check with the whole grant: 0" "$rc" "0"
says "and says it is held" "$out" "The whole of Full Disk Access is granted"
saysnt "nothing refused under it" "$out" "refused"
world; penv "macosDefaults claudeCode claudeHive filing backups bootstrapCopy sshKeySync safariBridge wblock"
out="$(gf --check)"; rc=$?
is "--check: everything needed readable or absent exits 0" "$rc" "0"
out="$(DA_ATTENDED=0 gf --check)"; rc=$?
is "--check: an unopened folder exits 2" "$rc" "2"
says "not checked" "$(printf '%s\n' "$out" | grep 'desktop widgets')" "not checked"
says "and says which and why" "$out" "Could not be told: desktop widgets"
# A directory where the database should be: an error that is not a refusal.
world; penv "safariSettings $ALL_OFF" 1; rm -f "$MSG/chat.db"; mkdir "$MSG/chat.db"
out="$(gf --check)"; rc=$?
is "--check: an unknown answer exits 2" "$rc" "2"
says "and says which and why" "$out" "Could not be told: Messages"
world; penv "macosDefaults finderDefaults claudeCode claudeHive filing backups bootstrapCopy sshKeySync safariBridge wblock" 1
rm -f "$MSG/chat.db"; mkfifo "$MSG/chat.db"
out="$(gf --check)"; rc=$?
is "--check: a hung read exits 2, not 0" "$rc" "2"
chmod 000 "$SAFARI"
gf --check >/dev/null; is "--check: and a refusal beside it exits 1" "$?" "1"

# The guide and --check agree under a refused parent.
world; penv "" 1; chmod 000 "$MSG"
out="$(gf)"
saysnt "a child of a refused folder is not 'not there yet'" "$(printf '%s\n' "$out" | grep Attachments)" "skip it"
saysnt "nor is the folder itself" "$out" "skip it"
out="$(gf --check)"
says "--check calls the child refused" "$(printf '%s\n' "$out" | grep 'Messages attachments')" "refused"
world; penv "" 1; rmdir "$MSG/Attachments"
says "control: really absent is skipped" "$(gf | grep Attachments)" "not there yet: skip it"
world; penv "safariSettings $ALL_OFF"
out="$(gf --check)"; rc=$?
is "nothing enabled needs anything: exit 0" "$rc" "0"
says "and it says so" "$out" "no protected folder"
gf --nonsense >/dev/null; is "an unknown argument is refused, and not as 'could not be told'" "$?" "64"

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
