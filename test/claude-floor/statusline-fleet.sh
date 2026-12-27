#!/usr/bin/env bash
# The status line's fleet word and the detached feed to `fleet quota
# ingest-statusline` (2026-11-30), against a scratch HOME and a stub `fleet`.
#
# What matters here is not only that the word appears but that it can never
# slow or break a refresh: the word comes from a one-line file a background
# job rebuilds, the feed is detached and not waited on, and every missing piece
# (no quota.json, no fleet, a broken cache, a login that is neither identity)
# leaves the line exactly as it was before.
set -u
W="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
SL="$W/scripts/claude-statusline.sh"
T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT
PASS=0; FAIL=0
ok()  { PASS=$((PASS+1)); printf '  PASS  %s\n' "$1"; }
bad() { FAIL=$((FAIL+1)); printf '  FAIL  %s\n' "$1"; }
is()  { if [ "$2" = "$3" ]; then ok "$1"; else bad "$1 (want '$3', got '$2')"; fi; }

# Run from a tmux pane, the status line would ask that server for the pane's
# size and print its short form.
unset TMUX TMUX_PANE
export HOME="$T/home"; mkdir -p "$HOME"
export FLEET_CACHE_DIR="$T/cache"; FLEET_CACHE="$FLEET_CACHE_DIR"
export SC_DELEGATION_DIR="$T/deleg"
NOW="$(date +%s)"
payload() { # payload <5h used> <7d used>
  printf '{"session_id":"sl-test","model":{"id":"claude-opus-5-5[1m]","display_name":"Opus 5.5"},"workspace":{"current_dir":"%s"},"effort":{"level":"high"},"context_window":{"used_percentage":42,"context_window_size":1000000},"rate_limits":{"five_hour":{"used_percentage":%s,"resets_at":%s},"seven_day":{"used_percentage":%s,"resets_at":%s}}}' \
    "$T" "$1" "$((NOW + 3600))" "$2" "$((NOW + 100000))"
}
strip() { sed $'s/\033\\[[0-9;]*m//g'; }
line() { payload "${1:-31}" "${2:-55}" | env "${@:3}" bash "$SL" | strip; }   # line <5h> <7d> [VAR=val ...]

# A stub fleet that logs its arguments and stdin, and is slow on purpose.
mkdir -p "$T/bin"
cat > "$T/bin/fleet" <<EOF
#!/bin/bash
{ printf 'ARGS %s\n' "\$*"; cat; printf '\n'; } >> "$T/fleet.log"
sleep "\${FAKE_FLEET_SLEEP:-0}"
EOF
chmod +x "$T/bin/fleet"
export FLEET_BIN="$T/bin/fleet"

mkdir -p "$FLEET_CACHE"
wait_for() { local i=0; while [ "$i" -lt 40 ]; do "$@" && return 0; sleep 0.05; i=$((i+1)); done; return 1; }
calls() { local n; n=$(grep -c '^ARGS ' "$T/fleet.log" 2>/dev/null); echo "${n:-0}"; }
calls_are() { [ "$(calls)" = "$1" ]; }

echo "================ no quota.json: the line is what it was ================"
base="$(line 31 55)"
case "$base" in *fleet*) bad "no fleet word without quota.json" ;; *) ok "no fleet word without quota.json" ;; esac
[ -e "$FLEET_CACHE/statusline-state.extended" ] && bad "no state file is made without quota.json" || ok "no state file is made without quota.json"
case "$base" in *"5h 31%"*"7d 55%"*) ok "the rate-limit windows still render" ;; *) bad "the rate-limit windows still render ($base)" ;; esac

echo
echo "================ the word, for each identity ================"
cat > "$FLEET_CACHE/quota.json" <<JSON
{"accounts": [
  {"tool": "claude", "account": "personal", "state": "on-pace", "hours_left": 53.4, "used": 40},
  {"tool": "claude", "account": "extended", "state": "drain", "hours_left": 9, "windows": {"week": {"used": 90, "resets_at": $((NOW + 7200 + 30))}}},
  {"tool": "codex", "account": "personal", "state": "hold", "hours_left": 1}
]}
JSON
PERSONAL="CLAUDE_CONFIG_DIR=$HOME/.claude-personal"
first="$(line 31 55 "$PERSONAL")"
case "$first" in *fleet*) bad "the first refresh waits for nothing (word may lag one refresh)" ;; *) ok "the first refresh does not wait for the rebuild" ;; esac
wait_for test -s "$FLEET_CACHE/statusline-state.personal" && ok "the background rebuild wrote the state file" || bad "the background rebuild wrote the state file"
second="$(line 31 55 "$PERSONAL")"
case "$second" in *"fleet on-pace 53h"*) ok "personal: the state word and the hours to the weekly reset (from hours_left)" ;; *) bad "personal: word and hours ($second)" ;; esac

line 31 55 -u CLAUDE_CONFIG_DIR >/dev/null
wait_for test -s "$FLEET_CACHE/statusline-state.extended" && ok "the extended state file is written" || bad "the extended state file is written"
case "$(line 31 55 -u CLAUDE_CONFIG_DIR)" in *"fleet drain 2h"*) ok "unset CLAUDE_CONFIG_DIR is the extended login (hours from windows.week.resets_at)" ;; *) bad "extended word ($(line 31 55 -u CLAUDE_CONFIG_DIR))" ;; esac
case "$(line 31 55 "CLAUDE_CONFIG_DIR=$HOME/.claude")" in *"fleet drain"*) ok "an explicit ~/.claude is the extended login too" ;; *) bad "explicit ~/.claude" ;; esac
case "$(line 31 55 "CLAUDE_CONFIG_DIR=$T/elsewhere")" in *fleet*) bad "another config dir gets no fleet word" ;; *) ok "another config dir gets no fleet word" ;; esac
case "$(line 31 55 "$PERSONAL")" in *"fleet hold"*) bad "another tool's row is never used" ;; *) ok "another tool's row is never used" ;; esac

echo
echo "================ the rebuild is launched once, not once per refresh ================"
# The state file is marked fresh before the rebuild runs, so a burst of
# refreshes sees a file newer than quota.json and launches nothing.
touch "$FLEET_CACHE/quota.json"
for _ in 1 2 3 4 5; do line 31 55 "$PERSONAL" >/dev/null; done
sleep 0.3
if ls "$FLEET_CACHE"/statusline-state.personal.* >/dev/null 2>&1; then bad "no temp file is left behind by the rebuild"; else ok "no temp file is left behind by the rebuild"; fi

echo
echo "================ the feed to fleet quota ingest-statusline ================"
rm -f "$T/fleet.log" "$FLEET_CACHE"/statusline-last.*
line 31 55 "$PERSONAL" >/dev/null
wait_for calls_are 1 && ok "the first refresh feeds the payload once" || bad "the first refresh feeds the payload once ($(calls))"
grep -q '^ARGS quota ingest-statusline --account personal$' "$T/fleet.log" && ok "the call is: quota ingest-statusline --account personal" || bad "call shape ($(head -1 "$T/fleet.log"))"
grep -q '"session_id":"sl-test"' "$T/fleet.log" && ok "the payload arrives on stdin" || bad "the payload arrives on stdin"
for _ in 1 2 3 4 5; do line 31 55 "$PERSONAL" >/dev/null; done
sleep 0.3
is "unchanged numbers inside 20 s feed nothing more" "$(calls)" "1"
line 32 55 "$PERSONAL" >/dev/null
wait_for calls_are 2 && ok "a changed 5h number feeds again" || bad "a changed 5h number feeds again ($(calls))"
# 20 s later with the same numbers: age the stamp instead of sleeping.
sed -i '' "s/|[0-9]*\$/|$((NOW - 60))/" "$FLEET_CACHE/statusline-last.personal"
line 32 55 "$PERSONAL" >/dev/null
wait_for calls_are 3 && ok "20 s without a feed feeds again, whatever the numbers" || bad "20 s rule ($(calls))"
line 31 55 -u CLAUDE_CONFIG_DIR >/dev/null
wait_for grep -q 'account extended' "$T/fleet.log" && ok "the work identity feeds as --account extended" || bad "extended feed"
before="$(calls)"
line 31 55 "CLAUDE_CONFIG_DIR=$T/elsewhere" >/dev/null
sleep 0.3
is "another config dir feeds nothing" "$(calls)" "$before"

echo
echo "================ never waited on, never fatal ================"
rm -f "$FLEET_CACHE"/statusline-last.*
s=$(python3 -c 'import time;print(time.time())')
FAKE_FLEET_SLEEP=3 line 40 60 "$PERSONAL" >/dev/null
e=$(python3 -c 'import time;print(time.time())')
awk -v s="$s" -v e="$e" 'BEGIN { exit !((e - s) < 1.5) }' && ok "a feed that sleeps 3 s does not delay the refresh" || bad "a slow feed delayed the refresh"

# stdout closes with the script even while a detached job is still running
# (Claude Code reads the line until EOF): capture through a pipe.
rm -f "$FLEET_CACHE"/statusline-last.*
s=$(python3 -c 'import time;print(time.time())')
payload 50 60 | FAKE_FLEET_SLEEP=3 CLAUDE_CONFIG_DIR="$HOME/.claude-personal" bash "$SL" | cat >/dev/null
e=$(python3 -c 'import time;print(time.time())')
awk -v s="$s" -v e="$e" 'BEGIN { exit !((e - s) < 1.5) }' && ok "the output pipe closes without waiting for the detached feed" || bad "the output pipe stayed open for the feed"

out="$(line 31 55 "FLEET_BIN=$T/bin/no-such-fleet" "$PERSONAL")"; is "no fleet binary: exit 0 and a line" "$([ -n "$out" ] && echo yes)" "yes"
printf 'not json' > "$FLEET_CACHE/quota.json"; rm -f "$FLEET_CACHE/statusline-state.personal"
out="$(line 31 55 "$PERSONAL")"; sleep 0.2
out="$(line 31 55 "$PERSONAL")"
case "$out" in *fleet*) bad "a broken quota.json shows no word" ;; *) ok "a broken quota.json shows no word and breaks nothing" ;; esac
case "$out" in *"5h 31%"*) ok "the rest of the line survives a broken quota.json" ;; *) bad "rest of line ($out)" ;; esac
printf '#!/bin/bash\nexit 1\n' > "$T/bin/failing"; chmod +x "$T/bin/failing"
rm -f "$FLEET_CACHE"/statusline-last.*
out="$(line 31 55 "FLEET_BIN=$T/bin/failing" "$PERSONAL")"; is "a failing fleet does not fail the line" "$([ -n "$out" ] && echo yes)" "yes"

echo
printf '%d passed, %d failed\n' "$PASS" "$FAIL"
[ "$FAIL" -eq 0 ]
