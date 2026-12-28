#!/usr/bin/env bash
# Offline contract for scripts/lib/parallel.sh: steps really overlap, the
# limit holds, output comes back in the order the steps were added (not the
# order they finished), a failure is named and reflected in the status, a step
# cannot read the terminal, and par_abort leaves nothing running -- not even a
# process that left the step's tree -- and reports what it stopped. Every case
# runs under /bin/bash too, because activation's bash is 3.2. The last section
# runs the suite against MUTANTS of the library, each of which it must fail
# (PAR_NO_MUTANTS=1 skips that section; the mutant runs set it).
set -u
W="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
LIB="${PAR_SUT:-$W/scripts/lib/parallel.sh}"
PASS=0; FAIL=0
ok()  { PASS=$((PASS+1)); printf '  PASS  %s\n' "$1"; }
bad() { FAIL=$((FAIL+1)); printf '  FAIL  %s\n' "$1"; }
is()  { if [ "$2" = "$3" ]; then ok "$1"; else bad "$1 (want '$3', got '$2')"; fi; }
has() { case "$2" in *"$3"*) ok "$1" ;; *) bad "$1 (no '$3' in: $2)" ;; esac; }

T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT
# gone <pid>: wait, bounded (2 s), until the process has ended; a condition, not a fixed sleep.
gone() { local n=0; while [ -n "${1:-}" ] && kill -0 "$1" 2>/dev/null && [ "$n" -lt 40 ]; do sleep 0.05; n=$((n+1)); done; }

for SH in bash /bin/bash; do
  echo "-- under $SH ($("$SH" -c 'echo $BASH_VERSION'))"

  # 1. Three 1-second steps at a limit of 3 finish in about one second.
  out="$("$SH" -c '. "$1"; par_begin 3
    par_step a sleep 1; par_step b sleep 1; par_step c sleep 1
    par_end; echo "rc=$? wall=$PAR_WALL serial=$PAR_SERIAL"' _ "$LIB")"
  wall="$(printf '%s\n' "$out" | sed -n 's/.*wall=\([0-9]*\).*/\1/p')"
  serial="$(printf '%s\n' "$out" | sed -n 's/.*serial=\([0-9]*\).*/\1/p')"
  if [ "${wall:-9}" -le 2 ]; then ok "$SH: three 1 s steps overlap (wall ${wall}s)"; else bad "$SH: three 1 s steps overlap (wall ${wall}s)"; fi
  if [ "${serial:-0}" -ge 3 ]; then ok "$SH: serial sum counts each step (${serial}s)"; else bad "$SH: serial sum counts each step (${serial}s)"; fi
  has "$SH: all succeeded -> rc 0" "$out" "rc=0"

  # 2. A limit of 1 runs them one at a time. Asked of the steps themselves, not
  # of the clock: on a busy runner two steps side by side also took 2 s, and the
  # no-limit mutant passed (CI, 2026-12-28).
  rm -rf "$T/running"
  # shellcheck disable=SC2016  # $1 belongs to the inner shells
  out="$("$SH" -c '. "$1"; par_begin 1
    one="mkdir \"\$0\" || { echo overlapped; exit 0; }; sleep 1; rmdir \"\$0\"; echo alone"
    par_step a sh -c "$one" "$2"; par_step b sh -c "$one" "$2"
    par_end' _ "$LIB" "$T/running" 2>/dev/null)"
  if [ "$(printf '%s\n' "$out" | grep -c alone)" = 2 ]; then ok "$SH: limit 1 serialises"; else bad "$SH: limit 1 serialises: $out"; fi

  # 3. Output is in add order even when the second step finishes first.
  out="$("$SH" -c '. "$1"; par_begin 2
    par_step slow sh -c "sleep 1; echo slow-said"
    par_step fast sh -c "echo fast-said"
    par_end' _ "$LIB")"
  order="$(printf '%s\n' "$out" | grep -E '^==> |said$' | tr '\n' '|')"
  is "$SH: replay order is add order" "$order" "==> slow|slow-said|==> fast|fast-said|"

  # 4. A failure is named, its exit status shown, and the group returns 1.
  out="$("$SH" -c '. "$1"; par_begin
    par_step good true
    par_step broken sh -c "echo oops; exit 3"
    par_end; echo "rc=$? failed=[$PAR_FAILED]"' _ "$LIB")"
  has "$SH: failed step's output kept" "$out" "oops"
  has "$SH: failed step's status shown" "$out" "broken: FAILED (exit 3)"
  has "$SH: group status and PAR_FAILED" "$out" "rc=1 failed=[broken]"

  # 5. A step that reads stdin gets /dev/null, not the terminal: it returns.
  # Under job control (`set -m`, as in an interactive caller), because a
  # non-interactive shell already gives an async list /dev/null by itself.
  out="$(printf 'should-not-be-read\n' | "$SH" -c 'set -m; . "$1"; par_begin
    par_step reader cat
    par_end; echo "rc=$?"' _ "$LIB")"
  case "$out" in *should-not-be-read*) bad "$SH: stdin is /dev/null" ;; *) ok "$SH: stdin is /dev/null" ;; esac

  # 6. par_abort kills a running step.
  "$SH" -c '. "$1"; par_begin
    par_step sleeper sh -c "echo \$\$ >\"$2/pid\"; exec sleep 30"
    n=0; while [ ! -s "$2/pid" ] && [ "$n" -lt 200 ]; do sleep 0.05; n=$((n+1)); done
    par_abort' _ "$LIB" "$T" >/dev/null
  pid="$(cat "$T/pid" 2>/dev/null)"
  gone "$pid"
  if [ -n "$pid" ] && ! kill -0 "$pid" 2>/dev/null; then ok "$SH: par_abort leaves nothing running"; else bad "$SH: par_abort leaves nothing running (pid ${pid:-?})"; kill "$pid" 2>/dev/null; fi
  rm -f "$T/pid"

  # 6b. ...and so does a process the step started that has left its tree
  # (reparented to PID 1): par_abort stops the step's whole process group, and
  # reports the step as interrupted.
  out="$("$SH" -c '. "$1"; par_begin
    par_step leaver sh -c "( sleep 30 & echo \$! >\"$2/orphan\" ); exec sleep 30"
    n=0; while [ ! -s "$2/orphan" ] && [ "$n" -lt 200 ]; do sleep 0.05; n=$((n+1)); done
    par_abort' _ "$LIB" "$T")"
  pid="$(cat "$T/orphan" 2>/dev/null)"
  gone "$pid"
  if [ -n "$pid" ] && ! kill -0 "$pid" 2>/dev/null; then ok "$SH: par_abort stops a process that left the step's tree"; else bad "$SH: par_abort stops a process that left the step's tree (pid ${pid:-?})"; kill "$pid" 2>/dev/null; fi
  has "$SH: par_abort reports the step as interrupted" "$out" "[parallel] leaver: interrupted after"
  rm -f "$T/orphan"

  # 7. Safe under set -u with no steps at all.
  out="$("$SH" -uc '. "$1"; par_begin; par_end; echo "rc=$? failed=[$PAR_FAILED]"' _ "$LIB" 2>&1)"
  is "$SH: an empty group under set -u" "$out" "rc=0 failed=[]"
done

# --- mutants: the suite must be able to fail --------------------------------
if [ -z "${PAR_NO_MUTANTS:-}" ]; then
  echo "== mutants: each must be caught =="
  mutant() {   # mutant <name> <sed-expression> <the FAIL line that must appear>
    local m="$T/mutant-$1.sh"
    sed "$2" "$LIB" >"$m"
    if cmp -s "$m" "$LIB"; then bad "mutant '$1' could not be built"; return; fi
    if PAR_SUT="$m" PAR_NO_MUTANTS=1 bash "${BASH_SOURCE[0]}" >"$m.out" 2>&1; then
      bad "mutant '$1' PASSED the suite"
    elif grep -q "FAIL  .*$3" "$m.out"; then
      ok "mutant '$1' fails at: $3"
    else
      bad "mutant '$1' failed, but not at: $3"
    fi
  }
  # A step that inherits the terminal can sit on a prompt nobody sees.
  mutant stdin-inherited 's#"\$@" </dev/null >#"$@" >#' "stdin is /dev/null"
  # A failed step that does not fail the group reads as a clean run.
  mutant rc-ignored 's#; failed=1; }#; }#' "group status and PAR_FAILED"
  # No slot limit: eight vendor downloads at once instead of four.
  mutant no-limit 's#while \[ "\$(_par_live)" -ge "\$PAR_LIMIT" \]#while false#' "limit 1 serialises"
  # No process group of its own: a step's SIGINT stays ignored and an
  # orphaned grandchild is out of par_abort's reach (PR #218 round 2).
  mutant no-group 's#^  set -m$#  :#' "stops a process that left the step's tree"
fi

echo
echo "parallel-steps: $PASS passed, $FAIL failed"
[ "$FAIL" -eq 0 ]
