#!/usr/bin/env bash
# tools-update names the step that failed (2026-12-11). Its one global `fail`
# used to be set by a bare `fail=1` in some forty places, so nix-switch printed
# "tools-update reported a failure" and, on the run after wBlock's memo took
# over, nothing on the console said which step. Now every such place calls
# tu_fail <name>, and the run ends with one WARNING line (nix-switch's summary
# keeps any line carrying that word) naming each failed step once.
#
# Offline: tu_fail and tu_failed_line are lifted out of the REAL script, run
# in bash 3.2 (/bin/bash) as well as the current bash, under `set -u`; the
# rest is structural, read off the real script, because driving all of
# tools-update needs the network and the keychain.
set -u
W="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT
PASS=0; FAIL=0
ok()  { PASS=$((PASS+1)); printf '  PASS  %s\n' "$1"; }
bad() { FAIL=$((FAIL+1)); printf '  FAIL  %s\n' "$1"; }
is()  { if [ "$2" = "$3" ]; then ok "$1"; else bad "$1 (want '$3', got '$2')"; fi; }
SCRIPT="$W/scripts/tools-update.sh"

sed -n '/^fail_steps=""/,/^# Track a side-project app/p' "$SCRIPT" >"$T/lift.sh"
if grep -q '^tu_failed_line()' "$T/lift.sh"; then ok "lifted tu_fail and tu_failed_line from the real script"
else bad "could not lift them"; printf '\n%d passed, %d failed\n' "$PASS" "$FAIL"; exit 1; fi

# drive <bash> <steps...>: the report after those steps failed (none = a clean run).
drive() {
  local sh="$1"; shift
  "$sh" -c 'set -u; fail=0; . "$1"; shift; for s in "$@"; do tu_fail "$s"; done; tu_failed_line; echo "fail=$fail"' _ "$T/lift.sh" "$@" 2>&1
}
for sh in /bin/bash bash; do
  echo "== $sh =="
  is "a clean run prints nothing but its status"  "$(drive "$sh")" "fail=0"
  is "one failed step is named"                   "$(drive "$sh" wBlock)" "WARNING: tools-update: failed step(s): wBlock
fail=1"
  is "several are listed in order"                "$(drive "$sh" wBlock vault xcodes | head -1)" "WARNING: tools-update: failed step(s): wBlock, vault, xcodes"
  is "a step failing twice is listed once"        "$(drive "$sh" codex codex | head -1)" "WARNING: tools-update: failed step(s): codex"
  is "a name that is a prefix of another is kept" "$(drive "$sh" "Claude Code" Claude | head -1)" "WARNING: tools-update: failed step(s): Claude Code, Claude"
  is "a failure with no name still reports"       "$("$sh" -c 'set -u; fail=1; . "$1"; fail=1; tu_failed_line' _ "$T/lift.sh" 2>&1)" "WARNING: tools-update: failed step(s): unnamed"
done

echo "== the real script =="
# Every fail=1 that is not a comment must sit inside the definition of tu_fail
# or inside one of the _tu_* parallel steps (each has its own `local fail`,
# reported by name through PAR_FAILED); anywhere else it would fail the run
# without a name.
stray="$(awk '
  /^_tu_[a-z_]*\(\) \{/ || /^tu_fail\(\) \{/ { infn = 1 }
  /^}/ { infn = 0 }
  /^[[:space:]]*#/ { next }
  /(^|[^a-z_])fail=1/ && !infn { printf "%d: %s\n", NR, $0 }
' "$SCRIPT")"
is "no bare fail=1 outside tu_fail and the parallel steps" "$stray" ""
last2="$(grep -v '^[[:space:]]*$' "$SCRIPT" | tail -2)"
is "the failed steps are printed right before the exit" "$last2" 'tu_failed_line
exit "$fail"'

# The two places a step's name comes from somewhere else are run, not read:
# the real line (or block) is lifted and driven with the real parallel.sh and
# the lifted tu_fail, so a rename that breaks the hand-over fails here.
par_line="$(grep -n '^par_end || tu_fail ' "$SCRIPT")"
is "one line hands the parallel group's result to tu_fail" "$(printf '%s\n' "$par_line" | grep -c .)" "1"
printf '%s\n' "${par_line#*:}" >"$T/par-line.sh"
sed -n '/^case "\$_wb_rc" in$/,/^esac$/p' "$SCRIPT" >"$T/wb-case.sh"
# The range must be the wBlock case and only it: an indented esac would let it
# run on into the next case in the script.
is "the lifted case is the wBlock one, and short" \
   "$(grep -c 'tu_fail "wBlock' "$T/wb-case.sh") $([ "$(wc -l <"$T/wb-case.sh")" -le 8 ] && echo short || echo "long: $(wc -l <"$T/wb-case.sh")")" "1 short"
is "the wBlock result block was lifted" "$(grep -c '^esac$' "$T/wb-case.sh")" "1"
for sh in /bin/bash bash; do
  echo "== $sh: names handed over =="
  out="$("$sh" -c 'set -u; fail=0; skipped=0; . "$1"; . "$2"
    par_begin 2; par_step "good step" true; par_step "bad step" false; par_step "worse step" false
    . "$3" >/dev/null 2>&1; tu_failed_line; echo "fail=$fail"' _ "$T/lift.sh" "$W/scripts/lib/parallel.sh" "$T/par-line.sh" 2>&1)"
  is "a failed parallel step is named, a good one is not" "$out" "WARNING: tools-update: failed step(s): bad step, worse step
fail=1"
  out="$("$sh" -c 'set -u; fail=0; skipped=0; . "$1"; . "$2"
    par_begin 2; par_step "good step" true
    . "$3" >/dev/null 2>&1; tu_failed_line; echo "fail=$fail"' _ "$T/lift.sh" "$W/scripts/lib/parallel.sh" "$T/par-line.sh" 2>&1)"
  is "a parallel group that passed names nothing" "$out" "fail=0"
  for rc in 0 75 1; do
    out="$("$sh" -c 'set -u; fail=0; skipped=0; . "$1"; _wb_rc="$3"; . "$2"; tu_failed_line; echo "fail=$fail skipped=$skipped"' _ "$T/lift.sh" "$T/wb-case.sh" "$rc" 2>&1)"
    case "$rc" in
      0)  is "wBlock exit 0 is not a failure"            "$out" "fail=0 skipped=0" ;;
      75) is "wBlock exit 75 is a skip, not a failure"   "$out" "fail=0 skipped=1" ;;
      1)  is "wBlock exit 1 names wBlock and its status" "$out" "WARNING: tools-update: failed step(s): wBlock (exit 1)
fail=1 skipped=0" ;;
    esac
  done
done

printf '\n%d passed, %d failed\n' "$PASS" "$FAIL"
[ "$FAIL" -eq 0 ]
