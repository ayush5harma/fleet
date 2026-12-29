#!/usr/bin/env bash
# scripts/claude-sudo-session.sh with a phone listening: no administrator
# dialog at the Mac, so the sudo goes on to reach PAM and the phone is asked
# (docs/phone-approval.md). With no phone, the dialog is what it was. sudo,
# osascript and remote-access are stubs; nothing raises a dialog or asks sudo.
#
#   bash test/phone-approval/hook.sh
set -u
W="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
S="$W/scripts/claude-sudo-session.sh"
T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT
PASS=0; FAIL=0
ok()  { PASS=$((PASS+1)); printf '  PASS  %s\n' "$1"; }
bad() { FAIL=$((FAIL+1)); printf '  FAIL  %s\n' "$1"; }
is()  { if [ "$2" = "$3" ]; then ok "$1"; else bad "$1 (want '$3', got '$2')"; fi; }
command -v jq >/dev/null 2>&1 || { printf 'SKIP  jq is not available here\n0 passed, 0 failed\n'; exit 77; }

cat >"$T/sudo" <<'STUB'
#!/bin/sh
[ -e "$FAKE_SUDO_FREE" ]
STUB
cat >"$T/osascript" <<'STUB'
#!/bin/sh
echo dialog >>"$DIALOGS"
STUB
cat >"$T/phone" <<'STUB'
#!/bin/sh
echo "$*" >>"$PHONE_CALLS"
[ ! -e "$FAKE_HANG" ] || sleep 30
[ -e "$FAKE_LISTENING" ]
STUB
chmod +x "$T/sudo" "$T/osascript" "$T/phone"
export FAKE_SUDO_FREE="$T/free" DIALOGS="$T/dialogs" PHONE_CALLS="$T/calls" \
       FAKE_HANG="$T/hang" FAKE_LISTENING="$T/listening"

# fire <command> [phone path]: one PreToolUse call; RC, OUT and the state.
fire() {
  rm -rf "$T/state" "$T/dialogs" "$T/calls" "$T/log"
  OUT="$(jq -n --arg c "$1" '{session_id:"s",tool_name:"Bash",tool_input:{command:$c}}' \
    | env HOME="$T" CLAUDE_SUDO_STATE="$T/state" CLAUDE_SUDO_LOG="$T/log" CLAUDE_SUDO_SUDO="$T/sudo" \
          CLAUDE_SUDO_OSASCRIPT="$T/osascript" CLAUDE_SUDO_PHONE="${2-$T/phone}" bash "$S" 2>/dev/null)"
  RC=$?
}
dialogs() { [ -e "$T/dialogs" ] && grep -c . "$T/dialogs" || echo 0; }
calls() { [ -e "$T/calls" ] && cat "$T/calls" || true; }

touch "$T/listening"
fire 'sudo launchctl list'
is "a phone listening: no dialog" "$(dialogs)" "0"
is "  the hook decides nothing and prints nothing" "$RC [$OUT]" "0 []"
is "  it asked remote-access" "$(calls)" "approvals listening"
is "  and did not count it as a refused dialog" "$(find "$T/state" -name '*.declined' 2>/dev/null | wc -l | tr -d ' ')" "0"
is "  the log says why" "$(grep -c 'a phone is listening' "$T/log")" "1"

rm "$T/listening"
fire 'sudo launchctl list'
is "nobody listening: the dialog, as before" "$(dialogs)" "1"
fire 'sudo launchctl list' "$T/no-such"
is "no remote-access installed: the dialog" "$(dialogs)" "1"
# The default path is the installed command: nothing there in this HOME.
fire 'sudo launchctl list' ""
is "the default path, absent: the dialog" "$(dialogs)" "1"
touch "$T/hang"
t0="$(date +%s)"; fire 'sudo launchctl list'
is "a remote-access that hangs: the dialog" "$(dialogs)" "1"
is "  after a bounded wait" "$([ $(($(date +%s) - t0)) -le 15 ] && echo yes)" "yes"
rm "$T/hang"

touch "$T/listening" "$T/free"
fire 'sudo id'
is "sudo needs no password: the phone is not asked about" "$(calls)" ""
rm "$T/free"
fire 'echo sudo'
is "a command that runs no sudo: nor then" "$(calls)$(dialogs)" "0"

# install-apps primes sudo once for a run of installers. With the rule the
# feature installs there is nothing to prime: each command asks for itself.
awk '/^ensure_sudo\(\) \{/ {p=1} p {print} p && /^\}/ {exit}' "$W/scripts/install-apps.sh" >"$T/ensure.sh"
prime() { rm -f "$T/sudo.calls"; (
  # shellcheck disable=SC1091
  . "$T/ensure.sh"
  sudo() { echo "$*" >>"$T/sudo.calls"; [ "$1" != -n ]; }
  # shellcheck disable=SC2034
  INSTALLER_PREFIX=(sudo)
  SUDO_FORGETS_RULE="$1" ensure_sudo >/dev/null ); RC=$?; }
: >"$T/rule"
prime "$T/rule"; is "install-apps: a sudo that remembers nothing is not primed" "$RC $(cat "$T/sudo.calls" 2>/dev/null)" "0 "
prime "$T/no-rule"; is "  and one that remembers is, as before" "$RC $(tr '\n' ' ' <"$T/sudo.calls")" "0 -n true -v "

printf '\n%d passed, %d failed\n' "$PASS" "$FAIL"
[ "$FAIL" -eq 0 ]
