#!/usr/bin/env bash
# scripts/fleet-session-end.sh, the SessionEnd hook that runs `fleet export` and
# `claude-hive --sessions-only` from a detached worker. Against stub commands
# in a scratch HOME: the hook returns before a slow command finishes, both
# commands run in that order with the right arguments, a hung command is killed
# at its bound and the next one still runs, an exit 3 is a quiet line, a nested
# session (CLAUDE_ARCHIVE_SKIP) does nothing, and the hook exits 0 whatever the
# commands do. Nothing real is read or written.
set -u
W="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
SCRIPT="$W/scripts/fleet-session-end.sh"
T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT
PASS=0; FAIL=0
ok()  { PASS=$((PASS+1)); printf '  PASS  %s\n' "$1"; }
bad() { FAIL=$((FAIL+1)); printf '  FAIL  %s\n' "$1"; }
is()  { if [ "$2" = "$3" ]; then ok "$1"; else bad "$1 (want '$3', got '$2')"; fi; }

H="$T/home"; mkdir -p "$H/.local/bin" "$H/.cache/system-config"
LOG="$H/.cache/system-config/fleet-session-end.log"
CALLS="$T/calls"
stub() {  # stub <name> <body>
  printf '#!/bin/sh\n%s\n' "$2" > "$H/.local/bin/$1"; chmod +x "$H/.local/bin/$1"
}
stub fleet 'echo "fleet $*" >> "'"$CALLS"'"; exit "${FLEET_STUB_RC:-0}"'
stub claude-hive 'echo "claude-hive $*" >> "'"$CALLS"'"; exit 0'
hook() {  # hook [env...]: run the hook the way Claude Code does, payload on stdin
  printf '{"session_id":"s","transcript_path":"/x"}' | env -i HOME="$H" PATH=/usr/bin:/bin "$@" bash "$SCRIPT"
}
wait_for() {  # wait_for <file> <pattern> <secs>
  local n=0
  while [ "$n" -lt $(( $3 * 10 )) ]; do grep -q "$2" "$1" 2>/dev/null && return 0; sleep 0.1; n=$((n + 1)); done
  return 1
}

echo "================ the hook returns at once and the worker runs both commands ================"
stub fleet 'sleep 1; echo "fleet $*" >> "'"$CALLS"'"; exit 0'
t0=$(date +%s)
hook; rc=$?
t1=$(date +%s)
is "the hook exits 0" "$rc" "0"
[ $((t1 - t0)) -lt 1 ] && ok "and returns before the one-second export has finished" || bad "the hook waited for the export ($((t1 - t0)) s)"
wait_for "$LOG" 'session end: done' 15 && ok "the worker finished" || bad "the worker never finished"
is "fleet export ran first, with that argument, then claude-hive --sessions-only" \
  "$(tr '\n' '|' < "$CALLS")" "fleet export|claude-hive --sessions-only|"
grep -q 'fleet export: ok' "$LOG" && grep -q 'claude-hive --sessions-only: ok' "$LOG" \
  && ok "the log says both were ok" || bad "the log does not say both were ok: $(cat "$LOG")"

echo "================ a hung command is killed at its bound and the next still runs ================"
: > "$CALLS"; : > "$LOG"
stub fleet 'sleep 30; echo "fleet $*" >> "'"$CALLS"'"'
hook FLEET_SESSION_END_BOUND=1 FLEET_SESSION_END_HIVE_BOUND=5
wait_for "$LOG" 'session end: done' 15 && ok "the worker finished despite the hang" || bad "the worker never finished"
grep -q 'fleet export: still running after 1 s, killed' "$LOG" && ok "the log names the kill" || bad "no kill line: $(cat "$LOG")"
is "claude-hive still ran after the hung export" "$(cat "$CALLS")" "claude-hive --sessions-only"

echo "================ exit 3 (the hive cannot be listed) is one quiet line ================"
: > "$CALLS"; : > "$LOG"
stub fleet 'echo "fleet $*" >> "'"$CALLS"'"; exit 3'
hook
wait_for "$LOG" 'session end: done' 15 && ok "the worker finished" || bad "the worker never finished"
grep -q 'the hive cannot be listed from here (exit 3)' "$LOG" && ok "the log says so" || bad "no exit-3 line: $(cat "$LOG")"

echo "================ a failing command never fails the hook ================"
: > "$CALLS"; : > "$LOG"
stub fleet 'exit 1'
hook; is "the hook exits 0 though fleet export exits 1" "$?" "0"
wait_for "$LOG" 'session end: done' 15 && ok "the worker finished" || bad "the worker never finished"
grep -q 'fleet export: exit 1' "$LOG" && ok "the exit status is logged" || bad "no exit-1 line: $(cat "$LOG")"

echo "================ a nested session, and a Mac with neither command ================"
: > "$CALLS"; : > "$LOG"
stub fleet 'echo "fleet $*" >> "'"$CALLS"'"'
hook CLAUDE_ARCHIVE_SKIP=1; rc=$?
sleep 1
is "a CLAUDE_ARCHIVE_SKIP session exits 0" "$rc" "0"
is "and starts no worker" "$(cat "$CALLS" "$LOG" 2>/dev/null)" ""
rm -f "$H/.local/bin/fleet" "$H/.local/bin/claude-hive"
# An isolated copy of the script and its lib, so "beside the script" holds
# nothing real: first neither command, then the two siblings a checkout has.
ISO="$T/iso"; mkdir -p "$ISO"; cp "$SCRIPT" "$ISO/fleet-session-end.sh"; cp -R "$W/scripts/lib" "$ISO/lib"
SCRIPT="$ISO/fleet-session-end.sh"
: > "$LOG"
hook; rc=$?
is "with neither command installed the hook still exits 0" "$rc" "0"
wait_for "$LOG" 'session end: done' 15 && ok "and the worker finishes" || bad "the worker never finished"
grep -q 'no fleet command found' "$LOG" && grep -q 'no claude-hive found' "$LOG" \
  && ok "naming what it could not find" || bad "the missing commands are not named: $(cat "$LOG")"
printf 'import sys\nopen(sys.argv[0] + ".calls", "a").write("fleet.py " + " ".join(sys.argv[1:]) + "\\n")\n' > "$ISO/fleet.py"
printf '#!/bin/sh\necho "claude-hive.sh $*" >> "%s/iso-calls"\n' "$T" > "$ISO/claude-hive.sh"
: > "$LOG"; : > "$T/iso-calls"
hook
wait_for "$LOG" 'session end: done' 15 && ok "the checkout's own scripts are the fallback" || bad "the worker never finished"
is "fleet.py is run through python3 beside the script" "$(cat "$ISO/fleet.py.calls" 2>/dev/null)" "fleet.py export"
is "claude-hive.sh is run through bash beside the script" "$(cat "$T/iso-calls")" "claude-hive.sh --sessions-only"

echo "================ the hook with a terminal on stdin does not wait for it ================"
# Run by hand, stdin is the terminal: the drain must not block there.
t0=$(date +%s)
env -i HOME="$H" PATH=/usr/bin:/bin CLAUDE_ARCHIVE_SKIP= bash "$SCRIPT" </dev/null >/dev/null 2>&1
[ $(( $(date +%s) - t0 )) -lt 3 ] && ok "an empty stdin returns at once" || bad "an empty stdin blocked"

echo
printf '%d passed, %d failed\n' "$PASS" "$FAIL"
[ "$FAIL" -eq 0 ]
