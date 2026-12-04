#!/usr/bin/env bash
# The `claude-bypass-allow` PermissionRequest hook's whole contract, as nine
# one-line inputs. It is a contract worth pinning because both ways it can
# break are SILENT: a hook that stops emitting the allow object just starts
# prompting again under --dangerously-skip-permissions, and a hook that emits
# the WRONG object turns a prompt into a refusal (measured 2026-09-20 -- the
# hooks reference page's shape is rejected by the binary). Nothing here runs
# Claude Code: the hook is a filter from stdin to stdout, so the nine cases
# are nine pipes. The by-effect proof against the real binary is in the PR.
set -u
# The checkout this suite belongs to, taken from the file's own path, so it
# runs from any clone or worktree without being edited.
W="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
HOOK="$W/scripts/claude-bypass-allow.sh"
PASS=0; FAIL=0
ok()  { PASS=$((PASS+1)); printf '  PASS  %s\n' "$1"; }
bad() { FAIL=$((FAIL+1)); printf '  FAIL  %s\n' "$1"; }
is()  { if [ "$2" = "$3" ]; then ok "$1"; else bad "$1 (want '$3', got '$2')"; fi; }

# The one output the binary accepts, as a literal: if this string and the
# script's printf ever drift apart, that is exactly the failure to catch.
ALLOW='{"hookSpecificOutput":{"hookEventName":"PermissionRequest","decision":{"behavior":"allow"}}}'

# run <stdin> -> sets OUT and RC
run() { OUT="$(printf '%s' "$1" | bash "$HOOK" 2>/dev/null)"; RC=$?; }

payload() {   # the shape the binary really sends, with the mode substituted
  printf '{"session_id":"t","cwd":"/tmp","hook_event_name":"PermissionRequest","tool_name":"Bash","tool_input":{"command":"echo hi"},"permission_mode":"%s"}' "$1"
}

echo "================ the one mode that is allowed ================"
run "$(payload bypassPermissions)"
is "bypassPermissions emits the allow object, byte for byte" "$OUT" "$ALLOW"
is "bypassPermissions exits 0"                               "$RC"  "0"

echo
echo "================ every other mode is silent ================"
# dontAsk is in the list because it is the mode most easily confused with
# bypass: it suppresses prompting for ALLOWED tools, it is not blanket consent.
for m in auto default acceptEdits plan dontAsk; do
  run "$(payload "$m")"
  is "$m emits nothing" "$OUT" ""
  is "$m exits 0"       "$RC"  "0"
done

echo
echo "================ the three ways the input can be wrong ================"
# A future payload that drops the field, a non-JSON body, and no stdin at all.
# All three must be silent: silence is the normal prompt path, never an allow.
run '{"session_id":"t","tool_name":"Bash"}'
is "a payload with no permission_mode emits nothing" "$OUT" ""
is "a payload with no permission_mode exits 0"       "$RC"  "0"

run 'not json at all {{{'
is "a non-JSON body emits nothing" "$OUT" ""
is "a non-JSON body exits 0"       "$RC"  "0"

run ''
is "empty stdin emits nothing" "$OUT" ""
is "empty stdin exits 0"       "$RC"  "0"

echo
echo "================ the mode is matched exactly ================"
# Anything but the exact string is silent -- no prefix, no case folding.
for m in bypass bypasspermissions BypassPermissions bypassPermissions2; do
  run "$(payload "$m")"
  is "'$m' is not bypassPermissions and emits nothing" "$OUT" ""
done

echo
printf '%d passed, %d failed\n' "$PASS" "$FAIL"
[ "$FAIL" -eq 0 ]
