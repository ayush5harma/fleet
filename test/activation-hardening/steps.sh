#!/usr/bin/env bash
# act_run (scripts/lib/activation-steps.sh) under the shells activation uses:
# `set -e` (nix-darwin's activate and home-manager's both run that way).
set -u
W="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
LIB="$W/scripts/lib/activation-steps.sh"
T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT
PASS=0; FAIL=0
ok()  { PASS=$((PASS+1)); printf '  PASS  %s\n' "$1"; }
bad() { FAIL=$((FAIL+1)); printf '  FAIL  %s\n' "$1"; }
is()  { if [ "$2" = "$3" ]; then ok "$1"; else bad "$1 (want '$3', got '$2')"; fi; }
says(){ case "$2" in *"$3"*) ok "$1" ;; *) bad "$1 -- no '$3' in: $2" ;; esac; }
lines() { if [ -f "$1" ]; then grep -c . "$1"; else echo 0; fi; }

# A scratch table with one step of each class, so these tests do not depend on
# the real table's contents (table.sh checks that against the Nix files).
TABLE="$T/steps.tsv"
printf '%s\n' \
  '# name	class	hint' \
  "opt-a	optional	first optional step" \
  "opt-b	optional	second optional step" \
  "ess-a	essential	an essential step" \
  "req-a	required	a required step" > "$TABLE"
WARN="$T/state/activation.warnings"
# One script, run under `set -eu -o pipefail` like an activation: the steps
# are real commands, and the marker lines say how far it got.
run() {  # run <body>: prints what the script printed, returns its status
  ( set -eu -o pipefail
    export HOME="$T/home" ACT_TABLE="$TABLE" ACT_WARN_FILE="$WARN"
    # shellcheck disable=SC1090
    . "$LIB"
    eval "$1" ) 2>&1
}

echo "================ 1. an optional step that fails does not stop the script ====="
out="$(run 'act_run opt-a false; echo AFTER-A; act_run opt-b true; echo AFTER-B')"; rc=$?
is "the script ran to its end"            "$rc" "0"
says "the step after the failure ran"     "$out" "AFTER-B"
says "one WARNING line names the step"    "$out" "WARNING: opt-a failed (exit 1)"
is "exactly one line was printed for it"  "$(printf '%s\n' "$out" | grep -c 'WARNING')" "1"
is "one record, for opt-a only"           "$(cut -f1 "$WARN")" "opt-a"
is "the record carries the exit status"   "$(cut -f4 "$WARN")" "exit 1"

echo "================ 2. the exit status is kept for the caller ================="
out="$(run 'act_run opt-a sh -c "exit 7"; echo "rc=$ACT_LAST_RC"')"
says "ACT_LAST_RC is the step status"     "$out" "rc=7"
out="$(run 'act_run opt-a true; echo "rc=$ACT_LAST_RC"')"
says "and 0 on success"                   "$out" "rc=0"

echo "================ 3. a second run is idempotent ============================="
rm -f "$WARN"
run 'act_run opt-a false' >/dev/null; first="$(cut -f1,2,4 "$WARN")"
run 'act_run opt-a false' >/dev/null; second="$(cut -f1,2,4 "$WARN")"
is "the same failure twice is one record" "$second" "$first"
is "still one line"                       "$(lines "$WARN")" "1"
run 'act_run opt-a true' >/dev/null
is "a later success clears the record"    "$(lines "$WARN")" "0"

echo "================ 4. a required step that fails stops the script ============"
rm -f "$WARN"
out="$(run 'act_run req-a sh -c "exit 5"; echo AFTER')"; rc=$?
is "exit status is the step's own"        "$rc" "5"
says "it says which required step"        "$out" "required activation step 'req-a' failed (exit 5)"
case "$out" in *AFTER*) bad "the script went on past a required failure" ;; *) ok "nothing after it ran" ;; esac
is "a required failure is not a warning"  "$(lines "$WARN")" "0"
out="$(run 'act_run req-a true; echo AFTER')"; rc=$?
is "a passing required step lets it go on" "$rc" "0"

echo "================ 5. an unclassified step is refused, loudly ================"
out="$(run 'act_run nope true; echo AFTER')"; rc=$?
is "an unknown name stops the script"     "$rc" "2"
says "and names the table"                "$out" "'nope' is not in"
out="$(run 'act_run nope true || echo CAUGHT=$?')"
says "even a caller's || sees status 2"   "$out" "CAUGHT=2"

echo "================ 6. a dry run records nothing =============================="
rm -f "$WARN"
run 'DRY_RUN_CMD=echo; act_run opt-a false' >/dev/null
is "no record file from a dry run"        "$([ -e "$WARN" ] && echo yes || echo no)" "no"

echo "================ 6b. root never writes the user's record (F16) =============="
rm -f "$WARN"; mkdir -p "$T/state"; printf 'opt-b\tuser\t1\texit 9\n' > "$WARN"
run 'ACT_EUID=0; act_run opt-a false; act_run opt-b true' >/dev/null
is "a root caller on the user record changes nothing" "$(cut -f1 "$WARN")" "opt-b"
rm -f "$WARN"

echo "================ 6c. an empty record is not rewritten on success (L1) ======="
mkdir -p "$T/state"; : > "$WARN"
ino_before="$(ls -i "$WARN" | cut -d' ' -f1)"
run 'act_run opt-a true; act_run opt-b true' >/dev/null
is "the same file, untouched"             "$(ls -i "$WARN" | cut -d' ' -f1)" "$ino_before"
rm -f "$WARN"

echo "================ 6d. an essential step warns and goes on, like optional ===="
out="$(run 'act_run ess-a false; echo AFTER')"; rc=$?
is "the script ran to its end"            "$rc" "0"
says "it warned"                          "$out" "WARNING: ess-a failed (exit 1)"
is "and was recorded"                     "$(cut -f1 "$WARN")" "ess-a"
out="$(run 'act_failed_essential')"
is "act_failed_essential names it"        "$out" "ess-a"
run 'act_run ess-a true' >/dev/null
out="$(run 'act_failed_essential || echo none')"
is "and not once it passed"               "$out" "none"
rm -f "$WARN"

echo "================ 6e. each switch's user half starts its own record (L4) ===="
mkdir -p "$T/state"
printf 'opt-a\tuser\t1\texit 1\nopt-b\troot\t1\texit 2\n' > "$WARN"
run 'act_begin_user' >/dev/null
is "the previous switch's user line is gone, the root one stays" "$(cut -f1,2 "$WARN" | tr '\t\n' ': ')" "opt-b:root "
run 'DRY_RUN_CMD=echo; act_begin_user' >/dev/null
is "a dry run leaves the record alone"    "$(lines "$WARN")" "1"
rm -f "$WARN"

echo "================ 7. a step is one command: a function works too ============"
out="$(run 'step() { echo inside; return 3; }; act_run opt-a step; echo "rc=$ACT_LAST_RC"')"
says "the function ran"                   "$out" "inside"
says "and its status was recorded"        "$out" "rc=3"

printf '\n%d passed, %d failed\n' "$PASS" "$FAIL"
[ "$FAIL" -eq 0 ]
