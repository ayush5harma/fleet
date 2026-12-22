#!/usr/bin/env bash
#
# claude-task, three hardenings (2026-12-13 review), against stub `claude` and
# `claude-tcc` programs and no fleet:
#   - a failing or hanging `claude-tcc refresh` never stops the dispatch;
#   - the dispatch runs the executable `claude-tcc path --refresh` answers,
#     as every other launch does, and the bare name when it cannot;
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
export SC_CLAUDE_TASK_TCC_TIMEOUT=2
# No fleet: the dispatch is the plain one. `claude` prints whatever
# $FX/claude.out holds, as `claude --bg` would, and records that it ran.
cat > "$W/bin/claude" <<'STUB'
#!/bin/sh
[ "$1" = "--bg" ] || exit 0
: > "$FX/claude.ran"
printf '%s\n' "${CLAUDE_CODE_RETRY_WATCHDOG:-unset}" > "$FX/claude.watchdog"
cat "$FX/claude.out"
STUB
# claude-tcc: behaves as $FX/tcc.mode says, and answers `path` with what
# $FX/tcc.path holds (nothing: the dispatch keeps the bare name).
cat > "$W/bin/claude-tcc" <<'STUB'
#!/bin/sh
printf '%s\n' "$*" >> "$FX/tcc.calls"
[ "$1" = path ] && cat "$FX/tcc.path" 2>/dev/null
case "$(cat "$FX/tcc.mode" 2>/dev/null)" in
  fail) exit 1 ;;
  hang) sleep 30 ;;
esac
exit 0
STUB
# The executable a launch would exec (the per-version bundle on a Mac). It
# says it was the one started.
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

: > "$W/tcc.mode"
dispatch "plain task"
is "a clean refresh: dispatches" "$RC" "0"
[ -e "$W/claude.ran" ] && ok "a clean refresh: claude started" || bad "a clean refresh: claude started"
# An unattended session is told to keep retrying a capacity error; the value
# is on the command, so nothing else this script starts carries it.
is "the dispatched session carries the retry watchdog" "$(cat "$W/claude.watchdog" 2>/dev/null)" "1"

echo fail > "$W/tcc.mode"
dispatch "task after a failing refresh"
is "claude-tcc refresh exits 1: the dispatch still succeeds" "$RC" "0"
[ -e "$W/claude.ran" ] && ok "claude-tcc refresh exits 1: claude started" || bad "claude-tcc refresh exits 1: claude started"
has "...with one warning line" "$(cat "$W/err")" "claude-tcc refresh failed"

echo hang > "$W/tcc.mode"
SECONDS=0; dispatch "task after a hanging refresh"
is "claude-tcc refresh hangs: the dispatch still succeeds" "$RC" "0"
[ -e "$W/claude.ran" ] && ok "claude-tcc refresh hangs: claude started" || bad "claude-tcc refresh hangs: claude started"
[ "$SECONDS" -lt 15 ] && ok "...within the bound (${SECONDS}s)" || bad "...within the bound (${SECONDS}s)"
has "...with the status named" "$(cat "$W/err")" "status 124"
: > "$W/tcc.mode"

echo "--- which executable is dispatched"
: > "$W/tcc.mode"; echo "$W/bundle/claude" > "$W/tcc.path"
rm -f "$W/claude.bundle"; dispatch "through the answered executable"
is "the dispatch succeeds" "$RC" "0"
[ -e "$W/claude.bundle" ] && ok "it runs what claude-tcc path answers" || bad "it runs what claude-tcc path answers"
echo fail > "$W/tcc.mode"; rm -f "$W/claude.bundle" "$W/tcc.calls"; dispatch "the same, after a failed refresh"
[ -e "$W/claude.ran" ] && [ ! -e "$W/claude.bundle" ] && ok "after a failed refresh: the bare claude" || bad "after a failed refresh: the bare claude"
is "...and claude-tcc is not asked a second time" "$(grep -c '^path' "$W/tcc.calls")" "0"
: > "$W/tcc.mode"; rm -f "$W/tcc.path"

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
