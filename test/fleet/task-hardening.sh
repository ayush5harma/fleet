#!/usr/bin/env bash
#
# claude-task, three hardenings (2026-12-13 review), against stub `claude` and
# `claude-tcc` programs and no fleet:
#   - the dispatch runs the executable `claude-tcc path --refresh` answers, as
#     every other launch does, asked once; a failing or hanging claude-tcc
#     leaves the bare `claude` and never stops the dispatch;
#   - the session id comes from the line that carries it;
#   - the task log stays one row per task whatever the task contains.
# Offline: nothing touches the owner's home, login or real Claude Code.
#
#   bash test/fleet/task-hardening.sh
set -u
REPO="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
TASK="${TASK_UNDER_TEST:-$REPO/scripts/claude-task.sh}"
W="$(mktemp -d)"
trap 'rm -rf "$W"' EXIT
pass=0; fail=0
ok()  { pass=$((pass + 1)); printf 'PASS  %s\n' "$1"; }
bad() { fail=$((fail + 1)); printf 'FAIL  %s\n' "$1"; }
is()  { if [ "$2" = "$3" ]; then ok "$1"; else bad "$1 (want '$3', got '$2')"; fi; }
has() { case "$2" in *"$3"*) ok "$1" ;; *) bad "$1 (no '$3' in: $2)" ;; esac; }

mkdir -p "$W/bin" "$W/home" "$W/repo"
git -C "$W/repo" init -q 2>/dev/null
export HOME="$W/home" FX="$W"
unset XDG_CACHE_HOME CLAUDE_CONFIG_DIR CLAUDE_SESSION_MODEL FLEET_REQUIRE_ROUTE
export SC_CLAUDE_BIN_TIMEOUT=2
unset SC_CLAUDE_BIN
# No fleet: the dispatch is the plain one. `claude` prints whatever
# $FX/claude.out holds, as `claude --bg` would, and records that it ran.
cat > "$W/bin/claude" <<'STUB'
#!/bin/sh
[ "$1" = "--bg" ] || exit 0
: > "$FX/claude.ran"
printf '%s\n' "${CLAUDE_CODE_RETRY_WATCHDOG:-unset}" > "$FX/claude.watchdog"
cat "$FX/claude.out"
STUB
# claude-tcc: behaves as $FX/tcc.mode says, and answers what $FX/tcc.path
# holds (nothing: the dispatch keeps the bare name).
cat > "$W/bin/claude-tcc" <<'STUB'
#!/bin/sh
printf '%s\n' "$*" >> "$FX/tcc.calls"
cat "$FX/tcc.path" 2>/dev/null
case "$(cat "$FX/tcc.mode" 2>/dev/null)" in
  fail) exit 1 ;;
  hang) sleep 30 ;;
esac
exit 0
STUB
# The executable a launch execs (a per-version bundle on a Mac); it records
# that it was the one started.
mkdir -p "$W/bundle"
cat > "$W/bundle/claude" <<'STUB'
#!/bin/sh
[ "$1" = "--bg" ] || exit 0
: > "$FX/claude.ran"
: > "$FX/claude.bundle"
cat "$FX/claude.out"
STUB
chmod +x "$W/bin/claude" "$W/bin/claude-tcc" "$W/bundle/claude"
export PATH="$W/bin:/usr/bin:/bin:/usr/sbin:/sbin"
# The caller's own value would make the watchdog check below pass by accident.
unset CLAUDE_CODE_RETRY_WATCHDOG
LOG="$W/home/.cache/system-config/claude-tasks.log"

dispatch() {   # dispatch <task>
  rm -f "$W/claude.ran"
  ( cd "$W/repo" && "$LSH" "$TASK" -r "$W/repo" "$1" </dev/null >"$W/out" 2>"$W/err" ); RC=$?
}

for LSH in bash /bin/bash; do
echo "=== claude-task under $LSH ==="
printf 'started background session abc123def456\n' > "$W/claude.out"

: > "$W/tcc.mode"; rm -f "$W/tcc.path" "$W/tcc.calls"
dispatch "plain task"
is "with nothing answered: dispatches" "$RC" "0"
[ -e "$W/claude.ran" ] && ok "with nothing answered: the bare claude started" || bad "with nothing answered: the bare claude started"
# An unattended session is told to keep retrying a capacity error; the value
# is on the command, so nothing else this script starts carries it.
is "the dispatched session carries the retry watchdog" "$(cat "$W/claude.watchdog" 2>/dev/null)" "1"

echo "$W/bundle/claude" > "$W/tcc.path"; rm -f "$W/claude.bundle" "$W/tcc.calls"
dispatch "through the answered executable"
is "an answered executable: the dispatch succeeds" "$RC" "0"
[ -e "$W/claude.bundle" ] && ok "it is what runs" || bad "it is what runs"
is "claude-tcc is asked once, for the launch path" "$(cat "$W/tcc.calls" 2>/dev/null)" "path --refresh"
rm -f "$W/tcc.path"

echo fail > "$W/tcc.mode"
dispatch "task after a failing claude-tcc"
is "claude-tcc exits 1: the dispatch still succeeds" "$RC" "0"
[ -e "$W/claude.ran" ] && ok "claude-tcc exits 1: claude started" || bad "claude-tcc exits 1: claude started"

echo hang > "$W/tcc.mode"
SECONDS=0; dispatch "task after a hanging claude-tcc"
is "claude-tcc hangs: the dispatch still succeeds" "$RC" "0"
[ -e "$W/claude.ran" ] && ok "claude-tcc hangs: claude started" || bad "claude-tcc hangs: claude started"
[ "$SECONDS" -lt 15 ] && ok "...within the bound (${SECONDS}s)" || bad "...within the bound (${SECONDS}s)"
: > "$W/tcc.mode"

echo "--- the session id"
last() { tail -1 "$LOG" | cut -f2; }
printf 'started background session abc123def456\n' > "$W/claude.out"; dispatch "t1"
is "from the word 'session'" "$(last)" "abc123def456"
printf 'background session 7f3a9c21-4d5e started\n' > "$W/claude.out"; dispatch "t2"
is "a word after the id is not the id" "$(last)" "7f3a9c21-4d5e"
printf 'Started in the background\n  claude logs 9a8b7c6d5e4f\n  claude attach 9a8b7c6d5e4f\nrunning detached everywhere\n' > "$W/claude.out"; dispatch "t3"
is "from the printed 'claude logs <id>' hint, not the last long word" "$(last)" "9a8b7c6d5e4f"
printf 'running detached\n' > "$W/claude.out"; dispatch "t4"
is "no id in the output: '?', not a word" "$(last)" "?"

echo "--- the log row"
printf 'started background session abc123def456\n' > "$W/claude.out"
rm -f "$LOG"
dispatch "$(printf 'first\tsecond\nthird \\ end')"
is "a task with a tab and a newline is ONE row" "$(wc -l < "$LOG" | tr -d ' ')" "1"
is "...with exactly five fields" "$(awk -F'\t' '{print NF}' "$LOG")" "5"
is "...the task escaped, readable" "$(cut -f5 "$LOG")" 'first\tsecond\nthird \\ end'
long="$(printf 'x%.0s' $(seq 1 2000))"
dispatch "$long"
is "a long task is capped" "$([ "$(tail -1 "$LOG" | cut -f5 | wc -c)" -lt 600 ] && echo capped)" "capped"
done

printf '%d passed, %d failed\n' "$pass" "$fail"
[ "$fail" -eq 0 ]
