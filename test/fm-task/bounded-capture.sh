#!/usr/bin/env bash
# PR #59 review, 2026-09-20: bounded_capture (scripts/lib/proc.sh) used to
# kill only the wrapper pid on a timeout, so a process the wrapper had
# BACKGROUNDED before hanging itself -- the shape a wedged `fm` call takes
# if the framework daemon forks and its CLI front-end then wedges -- was
# left running, reparented once its immediate parent died (reproduced
# against fm-task.sh with a stub `fm` doing `sleep 120 &`: the script
# returned in a few seconds but the sleep was still alive at PPID 1).
# Fixed by killing the whole process group, the fix run_bounded already
# had (PR #40). This proves the shared primitive directly, since every
# fm-task call -- and several other scripts -- depend on it.
set -u
W="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
# shellcheck source=../../scripts/lib/proc.sh
. "$W/scripts/lib/proc.sh"

PASS=0; FAIL=0
ok()  { PASS=$((PASS+1)); printf '  PASS  %s\n' "$1"; }
bad() { FAIL=$((FAIL+1)); printf '  FAIL  %s\n' "$1"; }

T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT
MARK="$T/wedged.pid"
OUT="$T/out"

echo "== bounded_capture kills a BACKGROUNDED child, not just the wrapper pid =="
t0=$(date +%s)
bounded_capture 2 1 "$OUT" bash -c "sleep 60 & echo \$! > '$MARK'; sleep 60"
rc=$?
t1=$(date +%s)
elapsed=$((t1 - t0))

if [ "$elapsed" -lt 10 ]; then ok "returned within the bound ($elapsed s)"; else bad "returned within the bound (took $elapsed s)"; fi
if [ "$rc" -eq 124 ]; then ok "reports the timeout (124)"; else bad "reports the timeout (124, got $rc)"; fi

sleep 1
wedged_pid="$(cat "$MARK" 2>/dev/null || echo '')"
if [ -n "$wedged_pid" ] && kill -0 "$wedged_pid" 2>/dev/null; then
  bad "the backgrounded child did not survive the bound (pid $wedged_pid still alive)"
  kill -9 "$wedged_pid" 2>/dev/null || true
else
  ok "the backgrounded child did not survive the bound"
fi

echo
echo "== bounded_capture_in: same group-kill, with stdin from a file =="
IN="$T/in"; printf 'hello\n' > "$IN"
rm -f "$MARK"
t0=$(date +%s)
bounded_capture_in 2 1 "$IN" "$OUT" bash -c "cat >/dev/null; sleep 60 & echo \$! > '$MARK'; sleep 60"
rc=$?
t1=$(date +%s)
elapsed=$((t1 - t0))
if [ "$elapsed" -lt 10 ]; then ok "returned within the bound ($elapsed s)"; else bad "returned within the bound (took $elapsed s)"; fi
if [ "$rc" -eq 124 ]; then ok "reports the timeout (124)"; else bad "reports the timeout (124, got $rc)"; fi
sleep 1
wedged_pid="$(cat "$MARK" 2>/dev/null || echo '')"
if [ -n "$wedged_pid" ] && kill -0 "$wedged_pid" 2>/dev/null; then
  bad "the backgrounded child did not survive the bound (pid $wedged_pid still alive)"
  kill -9 "$wedged_pid" 2>/dev/null || true
else
  ok "the backgrounded child did not survive the bound"
fi

echo
echo "== bounded_capture_in still delivers stdin to a command that finishes in time =="
echo "marker-content" > "$IN"
bounded_capture_in 5 1 "$IN" "$OUT" cat
if grep -q 'marker-content' "$OUT" 2>/dev/null; then
  ok "stdin reached the command"
else
  bad "stdin reached the command"
fi

echo
echo "== the bound holds on a PATH with no awk =="
# Home-manager runs activation steps on a store-only PATH: GNU coreutils and
# bash, no /usr/bin. hosts/common/home/agy.nix calls bounded_capture there,
# and on 2026-11-30 the switch printed "awk: command not found" and then
# "[: : integer expected" for it: the step count was empty, so the bound
# could not fire and a wedged agy would have held the switch open.
NOAWK="$T/noawk"; mkdir -p "$NOAWK"
for tool in bash sleep cat; do ln -s "$(command -v "$tool")" "$NOAWK/$tool"; done
t0=$(date +%s)
( PATH="$NOAWK"; bounded_capture 2 1 "$OUT" /bin/sleep 12 ) 2>"$T/noawk.err"
rc=$?
t1=$(date +%s)
elapsed=$((t1 - t0))
if [ "$elapsed" -lt 8 ]; then ok "returned within the bound ($elapsed s)"; else bad "returned within the bound (took $elapsed s)"; fi
if [ "$rc" -eq 124 ]; then ok "reports the timeout (124)"; else bad "reports the timeout (124, got $rc)"; fi
if [ -s "$T/noawk.err" ]; then bad "nothing was printed to stderr ($(head -n 1 "$T/noawk.err"))"; else ok "nothing was printed to stderr"; fi

echo
printf '%s passed, %s failed\n' "$PASS" "$FAIL"
[ "$FAIL" -eq 0 ]
