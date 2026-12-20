#!/usr/bin/env bash
# claude-hold-notice (2026-12-01): the UserPromptSubmit hook that stops a running
# session whose login the fleet has put on hold. A session cannot be moved, so
# the hook blocks the prompt and names the command that continues it on the
# other login, or the one that stays (--over). Everything here runs against a
# scratch cache and state dir.
set -u
W="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
HN="$W/scripts/claude-hold-notice.sh"
T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT
PASS=0; FAIL=0
ok()  { PASS=$((PASS+1)); printf '  PASS  %s\n' "$1"; }
bad() { FAIL=$((FAIL+1)); printf '  FAIL  %s\n' "$1"; }
is()  { if [ "$2" = "$3" ]; then ok "$1"; else bad "$1 (want '$3', got '$2')"; fi; }
has() { case "$2" in *"$3"*) ok "$1" ;; *) bad "$1 (no '$3' in: $2)" ;; esac; }

export HOME="$T/home"; mkdir -p "$HOME"
export FLEET_CACHE_DIR="$T/cache" FLEET_STATE_DIR="$T/state"
mkdir -p "$FLEET_CACHE_DIR" "$FLEET_STATE_DIR"
NOW="$(date +%s)"
# quota <extended week used> <personal week used> [read_at]. Every row's stored
# `state` says on-pace on purpose: it is the word of the last collect, which the
# hook must not trust (measured 2026-12-01, see the script's header).
quota() {
  local at="${3:-$NOW}"
  cat > "$FLEET_CACHE_DIR/quota.json" <<JSON
{"collected_at": $NOW, "accounts": [
  {"tool":"claude","account":"personal","state":"on-pace","read_at":$at,"windows":{"week":{"used":$2,"resets_at":$((NOW + 400000))},"five_hour":{"used":5,"resets_at":$((NOW + 9000))}}},
  {"tool":"claude","account":"extended","state":"on-pace","read_at":$at,"windows":{"week":{"used":$1,"resets_at":$((NOW + 100000))},"five_hour":{"used":5,"resets_at":$((NOW + 9000))}}},
  {"tool":"codex","account":"default","state":"hold","read_at":$at}
]}
JSON
}
# run <session id> [VAR=val ...]: the hook's stdin is the event JSON; the
# environment is the session's (interactive entrypoint unless overridden).
run() { local sid="$1"; shift; printf '{"hook_event_name":"UserPromptSubmit","session_id":"%s","prompt":"hi"}' "$sid" \
  | env -u CLAUDE_CONFIG_DIR CLAUDE_CODE_ENTRYPOINT=cli "$@" bash "$HN"; echo "rc=$?"; }
PERSONAL="CLAUDE_CONFIG_DIR=$HOME/.claude-personal"

echo "================ a login on hold: the prompt is blocked ================"
quota 81 48
out="$(run sess-aaa)"
is "extended on hold, personal free: the hook exits 0" "${out##*rc=}" "0"
is "the prompt is blocked" "$(printf '%s' "${out%rc=*}" | jq -r '.decision // empty' 2>/dev/null)" "block"
msg="$(printf '%s' "${out%rc=*}" | jq -r '.reason // empty' 2>/dev/null)"
has "names the login" "$msg" "extended"
has "says how much of the week is used" "$msg" "81%"
has "says when it resets" "$msg" "resets"
has "gives the exact command to continue, with the session id" "$msg" "claude --login personal -r sess-aaa"
has "and the one that stays on the held login" "$msg" "claude --login extended --over -r sess-aaa"
is "the output is one JSON object, decision and reason only" "$(printf '%s' "${out%rc=*}" | jq -c 'keys' 2>/dev/null)" '["decision","reason"]'
is "the next prompt of the same session is blocked too" "$(run sess-aaa | jq -r '.decision // empty' 2>/dev/null)" "block"
[ -e "$FLEET_CACHE_DIR/hold-notice" ] && bad "nothing is written beside the quota files" || ok "nothing is written beside the quota files"
is "a session the owner started with --over (SC_FLEET_OVER=1) is let through, silent" "$(run sess-aaa SC_FLEET_OVER=1)" "rc=0"
is "any other value of the marker does not let it through" "$(run sess-aaa SC_FLEET_OVER=0 | jq -r '.decision // empty' 2>/dev/null)" "block"
is "no session id on stdin: still blocked, the command falls back to -c" "$(printf '{}' | env -u CLAUDE_CONFIG_DIR CLAUDE_CODE_ENTRYPOINT=cli bash "$HN" | jq -r '.reason' 2>/dev/null | grep -c 'claude --login personal -c')" "1"

echo
echo "================ the personal login on hold names extended ================"
quota 48 81
has "personal on hold, extended free" "$(run sess-p "$PERSONAL")" "claude --login extended -r sess-p"

echo
echo "================ nothing to say ================"
quota 48 48
is "the login in use is not on hold: silent" "$(run s1)" "rc=0"
quota 81 48
is "a session on the OTHER login (personal, not on hold) is silent" "$(run s2 "$PERSONAL")" "rc=0"
quota 81 85
out="$(run s3)"
is "both on hold: still blocked (the rule stops a held login; --over is the owner's way on)" "$(printf '%s' "${out%rc=*}" | jq -r '.decision // empty' 2>/dev/null)" "block"
has "both on hold: says no other login is free" "$out" "No other Claude login is free"
has "both on hold: the command that stays" "$out" "claude --login extended --over -r s3"
case "$out" in *"claude --login personal"*) bad "both on hold: no command to another login" ;; *) ok "both on hold: no command to another login" ;; esac
quota 81 100
case "$(run s4)" in *"claude --login personal"*) bad "the other login out: no command to it" ;; *) ok "the other login out: no command to it" ;; esac
quota 81 48
is "headless (-p, entrypoint sdk-cli): silent" "$(run s5 CLAUDE_CODE_ENTRYPOINT=sdk-cli)" "rc=0"
: > "$FLEET_STATE_DIR/paused"
is "fleet paused: silent" "$(run s6)" "rc=0"
rm -f "$FLEET_STATE_DIR/paused"
quota 81 48 $((NOW - 86400))
is "a reading a day old: silent" "$(run s7)" "rc=0"
quota 81 48
is "a session id that is not a plain token: silent (it would be printed inside a command)" "$(run '../x')" "rc=0"
is "an unknown login directory: silent" "$(run s8 CLAUDE_CONFIG_DIR=/elsewhere)" "rc=0"
rm -f "$FLEET_CACHE_DIR/quota.json"
is "no quota.json: silent" "$(run s9)" "rc=0"
printf 'not json' > "$FLEET_CACHE_DIR/quota.json"
is "a broken quota.json: silent, exit 0" "$(run s10)" "rc=0"
quota 81 48
# The exit status alone, with the login named like every other case: this
# line used to inherit CLAUDE_CONFIG_DIR and compare the whole output, so it
# passed from a session of the personal login (48%, silent) and failed from
# the extended one (81%, the block is printed) (2026-12-20).
is "garbage on stdin: still exit 0" "$(printf 'x' | env -u CLAUDE_CONFIG_DIR CLAUDE_CODE_ENTRYPOINT=cli bash "$HN" >/dev/null; echo "rc=$?")" "rc=0"
is "garbage on stdin, a login not on hold: silent" "$(printf 'x' | env CLAUDE_CODE_ENTRYPOINT=cli $PERSONAL bash "$HN"; echo "rc=$?")" "rc=0"

echo
echo "================ the state is worked out from the newest reading and the policy ================"
quota 77 48
is "the stored reading says 77%: silent" "$(run n1)" "rc=0"
printf '{"at":%s,"five_hour":{"used":10,"resets_at":%s},"week":{"used":80,"resets_at":%s}}\n' "$((NOW + 5))" "$((NOW + 9000))" "$((NOW + 100000))" > "$FLEET_CACHE_DIR/statusline-extended.json"
has "the status line file is newer and says 80%: told" "$(run n2)" "80%"
printf '{"at":%s,"week":{"used":90,"resets_at":%s}}\n' "$((NOW - 100))" "$((NOW + 100000))" > "$FLEET_CACHE_DIR/statusline-extended.json"
quota 77 48
is "a status line file OLDER than the stored reading is ignored" "$(run n3)" "rc=0"
rm -f "$FLEET_CACHE_DIR/statusline-extended.json"
quota 81 48
mkdir -p "$T/cfg"; printf '{"hold_percent":90,"drain_hours":12}\n' > "$T/cfg/policy.json"
is "the flake's policy.json sets the threshold (90): 81% is silent" "$(run n4 FLEET_CONFIG_DIR="$T/cfg")" "rc=0"
cat > "$FLEET_CACHE_DIR/quota.json" <<JSON
{"accounts":[{"tool":"claude","account":"extended","read_at":$NOW,"windows":{"week":{"used":85,"resets_at":$((NOW + 36000))}}}]}
JSON
is "inside drain_hours (reset in 10 h) a high week is not a hold: silent" "$(run n5)" "rc=0"
cat > "$FLEET_CACHE_DIR/quota.json" <<JSON
{"accounts":[{"tool":"claude","account":"extended","read_at":$NOW,"windows":{"week":{"used":85,"resets_at":$((NOW - 60))}}}]}
JSON
is "a week that has already reset is not a hold: silent" "$(run n6)" "rc=0"
cat > "$FLEET_CACHE_DIR/quota.json" <<JSON
{"accounts":[{"tool":"claude","account":"extended","read_at":$NOW,"windows":{"week":{"used":100,"resets_at":$((NOW + 100000))}}}]}
JSON
is "a login that is out is not the hold's to announce: silent" "$(run n7)" "rc=0"
cat > "$FLEET_CACHE_DIR/quota.json" <<JSON
{"accounts":[{"tool":"claude","account":"extended","read_at":$NOW,"windows":{"week":{"used":85,"resets_at":$((NOW + 100000))}}}]}
JSON
case "$(run n8)" in *"claude --login personal"*) bad "no row for the other login: no command to it" ;; *) ok "no row for the other login: no command to it" ;; esac
quota 81 48

echo
echo "================ cost: one jq, nothing else on the quiet path ================"
quota 48 48
s=$EPOCHREALTIME
for _ in 1 2 3 4 5 6 7 8 9 10; do run speed >/dev/null; done
e=$EPOCHREALTIME
ms=$(( (${e/./} - ${s/./}) / 10000 ))
printf '  INFO  %s ms per prompt on the quiet path (10 runs, includes the harness fork)\n' "$ms"
[ "$ms" -lt 80 ] && ok "the quiet path is well under 80 ms" || bad "the quiet path took $ms ms"

echo
echo "$PASS passed, $FAIL failed"
[ "$FAIL" -eq 0 ]
