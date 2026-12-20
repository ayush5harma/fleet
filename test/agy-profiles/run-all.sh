#!/usr/bin/env bash
#
# Every file of the agy-profiles suite. Offline: each builds its world under
# mktemp -d, with a stub agy and a stub security; nothing touches the owner's
# agy, keychain, home or the network. nix.sh only evaluates.
#
#   bash test/agy-profiles/run-all.sh
set -u
cd "$(dirname "${BASH_SOURCE[0]}")" || exit 1
# Exit 77 = the file could not run here (nix or the keychain tool is missing):
# shown as SKIPPED, not a failure, and the runner then exits 77 unless
# something failed.
rc=0; pass=0; fail=0; skipped=0
for t in *.sh; do
  case "$t" in run-all.sh|common.sh) continue ;; esac
  out="$(mktemp)"
  bash "$t" > "$out" 2>&1; status=$?
  last="$(tail -1 "$out")"
  p="$(printf '%s' "$last" | sed -n 's/^\([0-9]*\) passed, .*/\1/p')"
  f="$(printf '%s' "$last" | sed -n 's/^[0-9]* passed, \([0-9]*\) failed/\1/p')"
  pass=$((pass + ${p:-0})); fail=$((fail + ${f:-0}))
  if [ "$status" -eq 0 ]; then
    printf '=== %-14s GREEN  (%s)\n' "$t" "$last"
  elif [ "$status" -eq 77 ]; then
    skipped=1
    printf '=== %-14s SKIPPED  (%s)\n' "$t" "$(grep -m1 SKIP "$out" | sed 's/^[[:space:]]*//')"
  else
    rc=1
    printf '=== %-14s RED\n' "$t"
    grep -v '^PASS' "$out" | sed 's/^/    /'
    [ -z "$f" ] && fail=$((fail + 1))
  fi
  rm -f "$out"
done
printf '%d passed, %d failed\n' "$pass" "$fail"
[ "$rc" -ne 0 ] || [ "$skipped" -eq 0 ] || rc=77
exit "$rc"
