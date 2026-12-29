#!/usr/bin/env bash
#
# The offline suite for an Apple ID session that expired while its password
# stayed in the keychain (2026-11-04).
#
#   bash test/xcode-2fa/run-all.sh
#
# The failure it pins: a nix-switch's unattended xcodes download re-signed in
# with the stored password, Apple sent a two-factor code to the owner's
# devices, xcodes read "nothing" from /dev/null twice ("The code that was
# entered is incorrect") and failed -- and because a credential was stored,
# xcode-signin stayed silent, so no prompt ever asked for the code.
#
# Everything is a stand-in: a stub `xcodes` (XCODES_BIN) that prints what
# xcodes 2.0.3 printed that night, a stub `security` first on PATH for
# "is a credential stored", a local copy of the xcodereleases feed
# (XCODE_RELEASES_FILE), a scratch HOME, cache and APPS_ROOT. No network, no
# keychain, nothing downloaded, nothing written outside the scratch tree.
# xcode-signin.sh still READS the real /Applications/Xcode.app for its status
# lines (it has no APPS_ROOT); no assertion depends on what it finds there.
# Exits non-zero on a failure.
set -u
cd "$(dirname "${BASH_SOURCE[0]}")/../.." || exit 1
REPO="$PWD"

BASH4=""
for b in /run/current-system/sw/bin/bash "/etc/profiles/per-user/${USER:-$(id -un)}/bin/bash" \
         /nix/var/nix/profiles/default/bin/bash; do
  [ -x "$b" ] && { BASH4="$b"; break; }
done
[ -n "$BASH4" ] || { echo "SKIP: no bash 4+ (fetch-installers.sh needs one)"; exit 77; }

SCR="$(mktemp -d "${TMPDIR:-/tmp}/xcode-2fa.XXXXXX")"
trap 'rm -rf "$SCR"' EXIT
mkdir -p "$SCR/home" "$SCR/cache" "$SCR/bin" "$SCR/apps" "$SCR/manifest"
DEST="common/Xcode_27_beta.xip"
MARK_2FA="$SCR/home/.cache/system-config/xcode-session.2fa"
MARK_MISSING="$SCR/home/.cache/system-config/xcode-session.missing"

# The real entry, alone, so the run exercises the curated fields and never
# merges app-sources.custom.json (none exists beside the scratch copy).
jq --arg d "$DEST" '{apps: {($d): .apps[$d]}}' "$REPO/app-sources.json" > "$SCR/manifest/app-sources.json"
jq -e --arg d "$DEST" '.apps[$d].resolver == "xcodes"' "$SCR/manifest/app-sources.json" >/dev/null \
  || { echo "FAIL: $DEST is not an xcodes entry in app-sources.json"; exit 1; }

cat > "$SCR/releases.json" <<'JSON'
[{"name": "Xcode", "version": {"number": "99.0", "build": "99Z999",
  "release": {"beta": 1}}}]
JSON

cat > "$SCR/bin/security" <<EOF
#!/bin/sh
[ -f "$SCR/stored" ] && exit 0
exit 44
EOF

# The stub xcodes: MODE=2fa replays the 2026-11-04 output, net a network
# failure, ok writes a (too small, so later rejected) xip and succeeds.
cat > "$SCR/bin/xcodes" <<EOF
#!/bin/sh
echo call >> "$SCR/xcodes.calls"
dir=""
while [ "\$#" -gt 0 ]; do [ "\$1" = --directory ] && dir="\$2"; shift; done
case "\$(cat "$SCR/mode")" in
  2fa)
    echo "Two-factor authentication is enabled for this account."
    echo 'Enter "sms" without quotes to exit this prompt and choose a phone number to send an SMS security code to.'
    printf 'Enter the 6 digit code from one of your trusted devices:'
    echo "The code that was entered is incorrect."
    echo "The code that was entered is incorrect."
    exit 1 ;;
  net) echo "Error: The network connection was lost." >&2; exit 1 ;;
  ok)  printf 'not a real xip' > "\$dir/Xcode_99.0_beta.xip"; exit 0 ;;
esac
exit 3
EOF
chmod +x "$SCR/bin/security" "$SCR/bin/xcodes"

# sc_seed_path puts the Nix profiles AHEAD of this PATH, so the stub only
# answers while none of them ships a `security`; otherwise the real keychain
# would be asked (read-only, but no longer a test).
for d in /run/current-system/sw/bin /nix/var/nix/profiles/system/sw/bin \
         "/etc/profiles/per-user/${USER:-$(id -un)}/bin" /nix/var/nix/profiles/default/bin \
         "$HOME/.nix-profile/bin" "$HOME/.local/bin"; do
  [ -x "$d/security" ] && { echo "FAIL: $d/security would shadow the stub"; exit 1; }
done

fails=0; passes=0
ok()   { passes=$((passes + 1)); printf '  ok    %s\n' "$1"; }
fail() { fails=$((fails + 1)); printf '  FAIL  %s\n' "$1"; [ -n "${2:-}" ] && sed 's/^/        /' "$2"; }
calls() { [ -f "$SCR/xcodes.calls" ] && wc -l < "$SCR/xcodes.calls" | tr -d ' ' || echo 0; }
reset() { rm -f "$SCR/xcodes.calls" "$MARK_2FA" "$MARK_MISSING"; rm -rf "$SCR/apps/Xcode.app"; }

fetch() {   # fetch <out-file> [ENV=VAL...]
  local out="$1"; shift
  env HOME="$SCR/home" PATH="$SCR/bin:$PATH" APPS_ROOT="$SCR/apps" \
    XCODES_BIN="$SCR/bin/xcodes" XCODE_RELEASES_FILE="$SCR/releases.json" "$@" \
    "$BASH4" "$REPO/scripts/fetch-installers.sh" ${FETCH_FLAGS:-} --no-manual --host testhost --only "$DEST" \
    "$SCR/manifest/app-sources.json" "$SCR/cache" > "$out" 2>&1 < /dev/null
}
fetch_dry() { FETCH_FLAGS=--dry-run fetch "$@"; }

# XCODE_SIGNIN_CONSOLE_USER is empty unless a case sets it: without a terminal
# --activation asks in a dialog when this user owns the console, and a test
# must never raise one on the screen of whoever runs it.
signin() {   # signin <out-file> <mode flag> [ENV=VAL...]
  local out="$1" flag="$2"; shift 2
  env HOME="$SCR/home" PATH="$SCR/bin:$PATH" XCODES_BIN="$SCR/bin/xcodes" \
    XCODE_SIGNIN_CONSOLE_USER="" XCODE_SIGNIN_ASK="$SCR/bin/ask" XCODE_SIGNIN_OPEN="$SCR/bin/opener" "$@" \
    "$BASH4" "$REPO/scripts/xcode-signin.sh" "$flag" "$SCR/manifest/app-sources.json" "$SCR/cache" \
    > "$out" 2>&1 < /dev/null
}
# The same with no controlling terminal, whoever runs the suite: a new session
# has none (a fork first when this process leads its group).
notty() {
  /usr/bin/perl -MPOSIX -e 'if (POSIX::setsid() < 0) { my $p = fork; if ($p) { waitpid($p, 0); exit($? >> 8) } POSIX::setsid() } exec @ARGV or exit 127' "$@"
}
signin_notty() {   # signin_notty <out-file> [ENV=VAL...]
  local out="$1"; shift
  notty env -u TMUX -u TMUX_PANE HOME="$SCR/home" PATH="$SCR/bin:$PATH" XCODES_BIN="$SCR/bin/xcodes" \
    XCODE_SIGNIN_CONSOLE_USER="$(id -un)" XCODE_SIGNIN_ASK="$SCR/bin/ask" XCODE_SIGNIN_OPEN="$SCR/bin/opener" \
    XCODE_SIGNIN_WAIT_SECS=20 "$@" \
    "$BASH4" "$REPO/scripts/xcode-signin.sh" --activation "$SCR/manifest/app-sources.json" "$SCR/cache" \
    > "$out" 2>&1 < /dev/null
}
# The stub asker answers what $SCR/answer holds (no file: it could show no
# dialog); the stub opener does what $SCR/open-mode says with the window file.
cat > "$SCR/bin/ask" <<EOF
#!/bin/sh
echo "\$1|\$2" >> "$SCR/ask.calls"
[ -f "$SCR/answer" ] || exit 1
cat "$SCR/answer"
EOF
cat > "$SCR/bin/opener" <<EOF
#!/bin/sh
echo "\$1" >> "$SCR/open.calls"
case "\$(cat "$SCR/open-mode" 2>/dev/null)" in
  ok)    echo 0 > "\${1%.command}.done" ;;
  run)   "\$1" > "$SCR/window.out" 2>&1 < /dev/null || : ;;   # open(1) does not wait for the window either
  never) echo "\$PPID" > "\${1%.command}.pid" ;;   # a window that is open and stays open
  dead)  echo 999999 > "\${1%.command}.pid" ;;      # a window whose process is gone, no status
  away)  echo "\$PPID" > "\${1%.command}.pid"; echo away > "\${1%.command}.done" ;;   # open, in a tmux session nobody is attached to
  nostart) : ;;
  *)     exit 1 ;;
esac
EOF
chmod +x "$SCR/bin/ask" "$SCR/bin/opener"
STAMP_ASK="$SCR/home/.cache/system-config/xcode-signin.stamp"
lines() { [ -f "$1" ] && wc -l < "$1" | tr -d ' ' || echo 0; }

echo "1. stored credential, Apple asks for a code"
reset; : > "$SCR/stored"; echo 2fa > "$SCR/mode"
fetch "$SCR/o1"; rc=$?
[ "$rc" -ne 0 ] && ok "the fetch fails" || fail "the fetch exited 0" "$SCR/o1"
[ -f "$MARK_2FA" ] && ok "the two-factor marker is written" || fail "no two-factor marker" "$SCR/o1"
[ ! -f "$MARK_MISSING" ] && ok "no 'no session' marker (a credential IS stored)" || fail "the missing-session marker was written"
grep -q "Apple asked for a two-factor code" "$SCR/o1" && ok "the error names the two-factor code" || fail "the error does not name it" "$SCR/o1"
grep -q "enter the code Apple shows" "$SCR/o1" && ok "the closing hint is the two-factor one" || fail "the closing hint is the generic one" "$SCR/o1"
[ "$(calls)" = 1 ] && ok "xcodes ran once" || fail "xcodes ran $(calls) times"

echo "2. the next unattended run leaves Apple alone"
fetch "$SCR/o2"; rc=$?
[ "$rc" -eq 0 ] && ok "waiting on the owner is not a second failure" || fail "the fetch exited $rc" "$SCR/o2"
grep -q "1 skipped, 0 failed" "$SCR/o2" && ok "the entry counts as skipped" || fail "not counted as skipped" "$SCR/o2"
grep -q "NOTE: Xcode is waiting on your Apple sign-in" "$SCR/o2" && ok "a NOTE names the sign-in" || fail "no NOTE" "$SCR/o2"
grep -q "enter the code Apple shows" "$SCR/o2" && ok "the closing hint is still printed" || fail "the closing hint is gone" "$SCR/o2"
[ "$(calls)" = 1 ] && ok "xcodes was NOT run again (no new code sent)" || fail "xcodes ran again: $(calls) calls" "$SCR/o2"
grep -q "not trying until then" "$SCR/o2" && ok "it says why it skipped" || fail "no reason printed" "$SCR/o2"

echo "3. xcode-signin sees it despite the stored credential"
signin "$SCR/o3" --check; rc=$?
[ "$rc" -eq 1 ] && ok "--check exits 1 (a sign-in is the fix)" || fail "--check exited $rc" "$SCR/o3"
grep -q "two-factor code" "$SCR/o3" && ok "--check names the two-factor code" || fail "--check is silent about it" "$SCR/o3"
if { exec 9<>/dev/tty; } 2>/dev/null; then
  exec 9>&-
  echo "  skip  --activation (this shell has a terminal, and the prompt would wait for it)"
else
  signin "$SCR/o3a" --activation; rc=$?
  [ "$rc" -eq 0 ] && ok "--activation exits 0" || fail "--activation exited $rc" "$SCR/o3a"
  grep -q "wants a two-factor code" "$SCR/o3a" && ok "--activation offers the sign-in (no longer silent)" \
    || fail "--activation stayed silent" "$SCR/o3a"
fi

echo "4. the interactive sign-in clears it"
echo ok > "$SCR/mode"
fetch "$SCR/o4" XCODES_INTERACTIVE=1
[ "$(calls)" = 2 ] && ok "xcodes ran (interactive is not skipped)" || fail "xcodes calls: $(calls)" "$SCR/o4"
[ ! -f "$MARK_2FA" ] && ok "the marker is gone after a successful download" || fail "the marker survived" "$SCR/o4"

echo "5. no download wanted, no sign-in asked for"
reset; : > "$SCR/stored"; mkdir -p "$SCR/home/.cache/system-config"; : > "$MARK_2FA"
mkdir -p "$SCR/apps/Xcode.app/Contents"
/usr/libexec/PlistBuddy -c 'Add :ProductBuildVersion string 99Z999' "$SCR/apps/Xcode.app/Contents/version.plist" >/dev/null
fetch "$SCR/o5"
grep -q "installed and current (Xcode.app build 99Z999)" "$SCR/o5" && ok "the current Xcode is recognised" || fail "not recognised" "$SCR/o5"
[ ! -f "$MARK_2FA" ] && ok "the moot marker is cleared" || fail "the marker survived a current Xcode" "$SCR/o5"
[ "$(calls)" = 0 ] && ok "xcodes never ran" || fail "xcodes ran $(calls) times"

echo "6. a network failure is not a two-factor prompt"
reset; : > "$SCR/stored"; echo net > "$SCR/mode"
fetch "$SCR/o6"
[ ! -f "$MARK_2FA" ] && ok "no two-factor marker" || fail "a network error wrote the marker" "$SCR/o6"
grep -q "xcodes download failed (an expired Apple ID session, or the network)" "$SCR/o6" \
  && ok "the generic error is kept" || fail "wrong error" "$SCR/o6"

echo "7. no stored credential still fails fast, before xcodes"
reset; rm -f "$SCR/stored"; echo 2fa > "$SCR/mode"
fetch "$SCR/o7"
[ "$(calls)" = 0 ] && ok "xcodes never ran" || fail "xcodes ran $(calls) times" "$SCR/o7"
[ -f "$MARK_MISSING" ] && ok "the missing-session marker is written" || fail "no missing-session marker" "$SCR/o7"

echo "8. a dry run predicts the skip and leaves the marker alone"
reset; : > "$SCR/stored"; echo 2fa > "$SCR/mode"
mkdir -p "$SCR/home/.cache/system-config"; : > "$MARK_2FA"
fetch_dry "$SCR/o8"
grep -q "would skip: Apple wants a two-factor code" "$SCR/o8" && ok "the dry run says it would skip" || fail "the dry run predicts a download" "$SCR/o8"
[ -f "$MARK_2FA" ] && ok "the marker survives the dry run" || fail "the dry run removed the marker"
mkdir -p "$SCR/apps/Xcode.app/Contents"
/usr/libexec/PlistBuddy -c 'Add :ProductBuildVersion string 99Z999' "$SCR/apps/Xcode.app/Contents/version.plist" >/dev/null
fetch_dry "$SCR/o8b"
[ -f "$MARK_2FA" ] && ok "a dry run over a current Xcode keeps the marker too" || fail "the dry run cleared a moot marker" "$SCR/o8b"
[ "$(calls)" = 0 ] && ok "xcodes never ran in a dry run" || fail "xcodes ran $(calls) times"

echo "9. a week-old marker lets one attempt through"
reset; : > "$SCR/stored"; echo 2fa > "$SCR/mode"
mkdir -p "$SCR/home/.cache/system-config"; : > "$MARK_2FA"
touch -t "$(date -v-8d +%Y%m%d%H%M)" "$MARK_2FA"
fetch "$SCR/o9"
[ "$(calls)" = 1 ] && ok "xcodes ran once" || fail "xcodes calls: $(calls)" "$SCR/o9"
grep -q "over a week old" "$SCR/o9" && ok "it says why it retried" || fail "no retry note" "$SCR/o9"
age=$(( $(date +%s) - $(/usr/bin/stat -f %m "$MARK_2FA" 2>/dev/null || echo 0) ))
[ "$age" -lt 60 ] && ok "Apple asked again, so the marker is fresh" || fail "the marker was not renewed (age ${age}s)" "$SCR/o9"
fetch "$SCR/o9b"
[ "$(calls)" = 1 ] && ok "and the next run holds back again" || fail "xcodes calls: $(calls)" "$SCR/o9b"

echo "10. no terminal: a dialog asks, a Terminal window takes the sign-in"
ten() { reset; : > "$SCR/stored"; mkdir -p "$SCR/home/.cache/system-config"; : > "$MARK_2FA"
        rm -f "$SCR/ask.calls" "$SCR/open.calls" "$SCR/answer" "$SCR/open-mode" "$STAMP_ASK" "$SCR/window.out"
        rm -rf "$SCR/home/.cache/system-config/xcode-signin"; }
WINDIR="$SCR/home/.cache/system-config/xcode-signin"
win() { ls "$WINDIR"/sign-in.*.command 2>/dev/null | head -1; }

ten; signin_notty "$SCR/t0" XCODE_SIGNIN_CONSOLE_USER=""; rc=$?
[ "$rc" -eq 0 ] && grep -q "nobody at this Mac's screen" "$SCR/t0" && ok "nobody at the console: skipped, exit 0" || fail "nobody case: rc $rc" "$SCR/t0"
[ "$(lines "$SCR/ask.calls")" = 0 ] && [ ! -f "$STAMP_ASK" ] && ok "  no dialog, and no 7-day stamp" || fail "  it asked or stamped with nobody there" "$SCR/t0"

ten; echo "Sign in" > "$SCR/answer"; echo ok > "$SCR/open-mode"
signin_notty "$SCR/t1"; rc=$?
[ "$rc" -eq 0 ] && grep -q "Signed in and fetched" "$SCR/t1" && ok "Sign in: the switch waits for the window and reports it" || fail "accept case: rc $rc" "$SCR/t1"
[ "$(lines "$SCR/ask.calls")" = 1 ] && [ "$(lines "$SCR/open.calls")" = 1 ] && ok "  asked once, one window" || fail "  ask/open counts: $(lines "$SCR/ask.calls")/$(lines "$SCR/open.calls")"
grep -q "two-factor code" "$SCR/ask.calls" && ok "  the dialog names the two-factor code" || fail "  the dialog text does not" "$SCR/ask.calls"
[ ! -f "$STAMP_ASK" ] && ok "  no 7-day stamp after a sign-in" || fail "  a sign-in wrote the decline stamp"
[ "$(calls)" = 0 ] && ok "  the activation step itself never runs xcodes" || fail "  xcodes ran $(calls) times from the step"

ten; echo "Not now" > "$SCR/answer"
signin_notty "$SCR/t2"; rc=$?
[ "$rc" -eq 0 ] && [ -f "$STAMP_ASK" ] && [ "$(lines "$SCR/open.calls")" = 0 ] && ok "Not now: stamped for 7 days, no window" || fail "decline case: rc $rc" "$SCR/t2"
signin_notty "$SCR/t2b"
[ "$(lines "$SCR/ask.calls")" = 1 ] && grep -q "asked <7d ago" "$SCR/t2b" && ok "  and the next switch does not ask again" || fail "  it asked again" "$SCR/t2b"

ten; echo "gave-up" > "$SCR/answer"
signin_notty "$SCR/t3"; rc=$?
[ "$rc" -eq 0 ] && [ ! -f "$STAMP_ASK" ] && [ "$(lines "$SCR/open.calls")" = 0 ] && grep -q "will ask again next rebuild" "$SCR/t3" \
  && ok "no answer: not a decision, asked again next time" || fail "timeout case: rc $rc" "$SCR/t3"

ten
signin_notty "$SCR/t4"; rc=$?
[ "$rc" -eq 0 ] && [ ! -f "$STAMP_ASK" ] && grep -q "Could not show the sign-in dialog" "$SCR/t4" && ok "no dialog possible: said so, no stamp" || fail "no-dialog case: rc $rc" "$SCR/t4"

ten; echo "Sign in" > "$SCR/answer"; echo run > "$SCR/open-mode"
signin_notty "$SCR/t5"; rc=$?
[ "$rc" -eq 0 ] && grep -q "ended without a download (status 2)" "$SCR/t5" && ok "the window file really runs xcode-signin (here it has no terminal: status 2)" || fail "window-run case: rc $rc" "$SCR/t5"
grep -q "needs a terminal" "$SCR/window.out" 2>/dev/null && ok "  and it was the interactive sign-in that ran" || fail "  the window ran something else" "$SCR/window.out"

ten; echo "Sign in" > "$SCR/answer"; echo never > "$SCR/open-mode"
mkdir -p "$WINDIR"; echo 0 > "$WINDIR/sign-in.999998.done"   # what a window from an earlier, dead switch left
echo 0 > "$WINDIR/sign-in.$$.done"                       # and the set of a switch that is still alive (this suite)
start=$(date +%s); signin_notty "$SCR/t6" XCODE_SIGNIN_WAIT_SECS=2; rc=$?; took=$(( $(date +%s) - start ))
[ "$rc" -eq 0 ] && grep -q "Still waiting on the sign-in window" "$SCR/t6" && [ "$took" -lt 15 ] && ok "a window nobody finishes: the switch moves on at its bound (${took}s)" || fail "wait-bound case: rc $rc after ${took}s" "$SCR/t6"
grep -q "Signed in" "$SCR/t6" && fail "  an earlier switch's window reported into this one" "$SCR/t6" || ok "  an earlier switch's done-file is not this switch's answer"
[ ! -e "$WINDIR/sign-in.999998.done" ] && ok "  and it was swept" || fail "  the stale done-file is still there"
[ -e "$WINDIR/sign-in.$$.done" ] && ok "  a live switch's files are left alone" || fail "  a live switch's done-file was swept"
rm -f "$WINDIR/sign-in.$$.done"
WIN="$(win)"
[ -n "$WIN" ] && [ "$(/usr/bin/stat -f %Lp "$WIN")" = 700 ] && ok "  the window file is private to the user (0700)" || fail "  window file missing or wrong mode"
grep -Eqi 'password|XCODES_(USERNAME|PASSWORD)' "$WIN" && fail "  the window file carries a credential variable" "$WIN" || ok "  the window file holds a command line and nothing else"

# A closed window is a hangup. The window file as written, with only its
# sign-in line swapped for a sleep, must still leave its status behind.
if [ -n "$WIN" ]; then
  sed 's|^XCODE_SIGNIN_FROM_SWITCH=1 .*|sleep 30|' "$WIN" > "$SCR/hup.command"; chmod 700 "$SCR/hup.command"
  grep -q '^sleep 30$' "$SCR/hup.command" || fail "  the sign-in line was not found in the window file" "$WIN"
  d="${WIN%.command}.done"; rm -f "$d" "${WIN%.command}.pid"
  env -u TMUX -u TMUX_PANE /bin/bash "$SCR/hup.command" > /dev/null 2>&1 & hp=$!
  i=0; while [ ! -f "${WIN%.command}.pid" ] && [ "$i" -lt 50 ]; do sleep 0.1; i=$((i + 1)); done
  wp="$(cat "${WIN%.command}.pid" 2>/dev/null)"
  [ "$wp" = "$hp" ] && ok "  the window records its own pid" || fail "  pid file: '${wp}' for $hp"
  # Terminal hangs up the whole foreground group, and bash runs a trap only
  # once its foreground child is gone: wait for the child, then signal both.
  i=0; while ! pgrep -P "$hp" > /dev/null 2>&1 && [ "$i" -lt 50 ]; do sleep 0.1; i=$((i + 1)); done
  pkill -HUP -P "$hp" 2>/dev/null; kill -HUP "$hp" 2>/dev/null; wait "$hp" 2>/dev/null
  [ "$(cat "$d" 2>/dev/null)" = 129 ] && [ ! -e "${WIN%.command}.pid" ] && ok "  a closed window (HUP) still writes its status and drops its pid" || fail "  after HUP: done='$(cat "$d" 2>/dev/null)'"
fi

# Inside tmux a closed window is not a hangup: the session stays and so does
# the sign-in. The window file as written (sign-in line swapped for a sleep)
# runs in a pane of a private tmux server: silent while a client is on the
# session; once nobody is, it reports `away` and itself keeps running.
if [ -n "$WIN" ] && command -v tmux > /dev/null 2>&1 && command -v python3 > /dev/null 2>&1; then
  ten; echo "Sign in" > "$SCR/answer"; echo never > "$SCR/open-mode"
  signin_notty "$SCR/t6t" XCODE_SIGNIN_WAIT_SECS=1 XCODE_SIGNIN_AWAY_SECS=2
  TW="$(win)"
  grep -q '^away_secs=2$' "$TW" 2>/dev/null && ok "  the window file carries the away bound" || fail "  no away bound in the window file" "$TW"
  sed 's|^XCODE_SIGNIN_FROM_SWITCH=1 .*|sleep 60|' "$TW" > "$SCR/tm.command"; chmod 700 "$SCR/tm.command"
  td="${TW%.command}.done"; tp="${TW%.command}.pid"; rm -f "$td" "$tp"
  TMSOCK="xcode-2fa-$$"
  tm() { env -u TMUX -u TMUX_PANE tmux -L "$TMSOCK" -f /dev/null "$@"; }
  tm new-session -d -s w -x 80 -y 24 'sleep 120' 2>/dev/null
  env -u TMUX -u TMUX_PANE python3 -I -c 'import pty, sys; pty.spawn(sys.argv[1:])' \
    tmux -L "$TMSOCK" attach-session -t w > /dev/null 2>&1 < /dev/null & cp=$!
  i=0; while [ "$(tm display-message -p -t w '#{session_attached}' 2>/dev/null)" != 1 ] && [ "$i" -lt 50 ]; do sleep 0.1; i=$((i + 1)); done
  if [ "$(tm display-message -p -t w '#{session_attached}' 2>/dev/null)" = 1 ]; then
    tm respawn-pane -k -t w "/bin/bash '$SCR/tm.command'"
    i=0; while [ ! -f "$tp" ] && [ "$i" -lt 50 ]; do sleep 0.1; i=$((i + 1)); done
    sleep 5
    [ -f "$tp" ] && [ ! -f "$td" ] && kill -0 "$(cat "$tp")" 2>/dev/null \
      && ok "  inside tmux with a client attached: the window is left alone (5s, bound 2s)" || fail "  the window ended under an attached client: done='$(cat "$td" 2>/dev/null)'"
    kill "$cp" 2>/dev/null; wait "$cp" 2>/dev/null
    wpid="$(cat "$tp" 2>/dev/null)"; kid="$(pgrep -P "$wpid" -x sleep 2>/dev/null | head -1)"
    start=$(date +%s); i=0; while [ ! -f "$td" ] && [ "$i" -lt 150 ]; do sleep 0.1; i=$((i + 1)); done; took=$(( $(date +%s) - start ))
    [ "$(cat "$td" 2>/dev/null)" = away ] && ok "  its window closed (nobody attached): it reports away (${took}s)" \
      || fail "  after the client left: done='$(cat "$td" 2>/dev/null)' after ${took}s (tmux session: $(tm display-message -p -t w 'attached=#{session_attached}' 2>&1 | head -1); window pid ${wpid:-gone}, its children: $(pgrep -P "${wpid:-0}" 2>/dev/null | tr '\n' ' '))"
    [ -n "$wpid" ] && kill -0 "$wpid" 2>/dev/null && [ -n "$kid" ] && kill -0 "$kid" 2>/dev/null && [ -f "$tp" ] \
      && ok "  and the sign-in itself is left running for whoever comes back" || fail "  the window or its sign-in was ended (window ${wpid:-?}, child ${kid:-?})"
    sleep 2
    [ "$(pgrep -P "${wpid:-0}" 2>/dev/null | wc -l | tr -d ' ')" = 1 ] && ok "  and the watch has ended (one report, not one a second)" || fail "  the watcher is still running: $(pgrep -P "${wpid:-0}" | tr '\n' ' ')"
  else
    kill "$cp" 2>/dev/null
    echo "  skip  the tmux window case (no client could attach here)"
  fi
  tm kill-server 2>/dev/null
  rm -f "$td" "$tp"
else
  echo "  skip  the tmux window case (needs tmux and python3)"
fi

ten; echo "Sign in" > "$SCR/answer"; echo dead > "$SCR/open-mode"
start=$(date +%s); signin_notty "$SCR/t6b"; rc=$?; took=$(( $(date +%s) - start ))
[ "$rc" -eq 0 ] && grep -q "closed without a result" "$SCR/t6b" && [ "$took" -lt 10 ] && ok "a window that died without a status: the switch moves on at once (${took}s, bound 20s)" || fail "dead-window case: rc $rc after ${took}s" "$SCR/t6b"

ten; echo "Sign in" > "$SCR/answer"; echo away > "$SCR/open-mode"
start=$(date +%s); signin_notty "$SCR/t6d"; rc=$?; took=$(( $(date +%s) - start ))
AW="$(win)"
[ "$rc" -eq 0 ] && grep -q "Nobody is at the sign-in window" "$SCR/t6d" && [ "$took" -lt 10 ] && ok "a window that reports away: the switch moves on at once (${took}s, bound 20s)" || fail "away case: rc $rc after ${took}s" "$SCR/t6d"
[ -n "$AW" ] && [ -f "$AW" ] && [ -f "${AW%.command}.pid" ] && [ ! -e "${AW%.command}.done" ] && ok "  and leaves the window its files, taking only the status" || fail "  away case: the window's files were removed"
if [ -f "$STAMP_ASK" ]; then fail "  away case wrote the 7-day stamp"; else ok "  and writes no 7-day stamp"; fi

ten; echo "Sign in" > "$SCR/answer"; echo nostart > "$SCR/open-mode"
start=$(date +%s); signin_notty "$SCR/t6c" XCODE_SIGNIN_START_SECS=2; rc=$?; took=$(( $(date +%s) - start ))
[ "$rc" -eq 0 ] && grep -q "did not start within 2s" "$SCR/t6c" && [ "$took" -lt 10 ] && ok "a window that never starts: the switch moves on (${took}s, bound 20s)" || fail "no-start case: rc $rc after ${took}s" "$SCR/t6c"

ten; echo "Sign in" > "$SCR/answer"
signin_notty "$SCR/t7"; rc=$?
[ "$rc" -eq 0 ] && grep -q "Could not open a Terminal window" "$SCR/t7" && ok "an opener that fails: said so, exit 0" || fail "opener-fails case: rc $rc" "$SCR/t7"

echo "11. channel 'latest': the highest version, whatever was published last"
# The shipped entry asks for "latest". Each feed below is newest-first by date,
# as xcodereleases.com serves it, and puts a lower or less final build on top.
is()  { [ "$2" = "$3" ] && ok "$1" || fail "$1 (want '$3', got '$2')"; }
x()   { printf '{"name":"Xcode","version":{"number":"%s","build":"%s","release":%s}}' "$1" "$2" "$3"; }
feed() { local IFS=,; printf '[%s]\n' "$*" > "$SCR/releases.json"; }
# The stub from here on records what it was asked for and downloads nothing.
cat > "$SCR/bin/xcodes" <<EOF
#!/bin/sh
: > "$SCR/xcodes.args"
while [ "\$#" -gt 0 ]; do
  case "\$1" in --directory) shift ;; *) printf '%s\n' "\$1" >> "$SCR/xcodes.args" ;; esac
  shift
done
exit 1
EOF
chmod +x "$SCR/bin/xcodes"
cp "$SCR/manifest/app-sources.json" "$SCR/manifest.shipped"
channel() {   # channel <name>: the shipped entry with another channel
  jq --arg d "$DEST" --arg c "$1" '.apps[$d].channel = $c' "$SCR/manifest.shipped" > "$SCR/manifest/app-sources.json"
}
# picks <case> <resolved> <what xcodes is asked for>
picks() {
  reset; : > "$SCR/stored"; rm -f "$SCR/xcodes.args"
  fetch "$SCR/o11"
  is "$1: resolves $2" "$(sed -n 's/^ *latest: Xcode //p' "$SCR/o11")" "$2"
  is "$1: asks xcodes for $3" "$(sed 1d "$SCR/xcodes.args" 2>/dev/null)" "$3"
}
is "the shipped entry follows 'latest'" "$(jq -r --arg d "$DEST" '.apps[$d].channel' "$SCR/manifest.shipped")" "latest"

feed "$(x 27.2.1 27B90 '{"release":true}')" "$(x 27.3 27C47 '{"release":true}')"
picks "an older line's point release on top" "27.3 (27C47)" --latest

feed "$(x 27.2 27B52 '{"release":true}')" "$(x 27.3 27C5035i '{"beta":2}')" "$(x 27.3 27C5020n '{"beta":1}')"
picks "a newer beta under an older stable" "27.3 beta 2 (27C5035i)" --latest-prerelease

feed "$(x 27.3 27C40 '{"rc":1}')" "$(x 27.3 27C47 '{"release":true}')"
picks "rc and release of one number" "27.3 (27C47)" --latest

feed "$(x 27.3 27C5099 '{"beta":9}')" "$(x 27.3 27C40 '{"rc":1}')" "$(x 27.3 27C41 '{"rc":2}')"
picks "beta, rc 1 and rc 2 of one number" "27.3 rc 2 (27C41)" "27.3 Release Candidate 2"

feed "$(x 9.4.1 9F2000 '{"release":true}')" "$(x 9.4 9F1027a '{"gm":true}')" "$(x 9.3 9E1 '{"gmSeed":1}')" \
  "$(x 8.0 8S1 '{"dp":6}')" "$(x 27.0 27A1 '{"beta":1}')"
picks "old kinds in the feed, numbers compared as numbers" "27.0 beta 1 (27A1)" --latest-prerelease

feed "$(x 27.9 27J1 '{"release":true}')" "$(x 27.10 27K1 '{"release":true}')"
picks "27.10 is past 27.9" "27.10 (27K1)" --latest

feed "$(x 27.3 27C47 '{"release":true}')" "$(x 27.3 27C46 '{"release":true}')"
picks "two builds of one release: the feed's first" "27.3 (27C47)" --latest

# xcodes' own --latest-prerelease takes the newest by DATE (XcodesKit
# latestPrerelease), so where that is another build the version is named.
feed "$(x 27.2.1 27B91 '{"rc":1}')" "$(x 27.3 27C5035i '{"beta":2}')"
picks "an older line's rc dated after the newest beta" "27.3 beta 2 (27C5035i)" "27.3 Beta 2"
feed "$(x 27.2.1 27B91 '{"beta":2}')" "$(x 27.3 27C5020n '{"beta":1}')"
picks "the same, at beta 1" "27.3 beta 1 (27C5020n)" "27.3 Beta"
feed "$(x 27.2.1 27B91 '{"beta":2}')" "$(x 27.3 27C47 '{"rc":1}')"
picks "the same, at rc 1" "27.3 rc 1 (27C47)" "27.3 Release Candidate"

echo "12. the two older channels resolve as they did"
feed "$(x 27.2 27B5 '{"beta":3}')" "$(x 27.3 27C5 '{"beta":1}')" "$(x 27.1 27A9 '{"release":true}')" "$(x 27.2 27B52 '{"release":true}')"
channel prerelease
picks "prerelease takes the feed's first" "27.2 beta 3 (27B5)" --latest-prerelease
channel release
picks "release takes the first release" "27.1 (27A9)" --latest

echo
echo "$passes passed, $fails failed"
[ "$fails" -eq 0 ]
