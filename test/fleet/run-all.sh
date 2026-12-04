#!/usr/bin/env bash
#
# Every file of the fleet suite. Offline: each builds its world under mktemp -d.
# A work package adds its own file here by name; the list is the suite.
#
#   bash test/fleet/run-all.sh
set -u
cd "$(dirname "${BASH_SOURCE[0]}")" || exit 1
rc=0
for t in *.sh; do
  [ "$t" = "run-all.sh" ] && continue
  out="${TMPDIR:-/tmp}/fleet-suite.$$"
  if bash "$t" > "$out" 2>&1; then
    printf '=== %-26s GREEN  (%s)\n' "$t" "$(tail -1 "$out")"
  else
    rc=1
    printf '=== %-26s RED\n' "$t"
    grep -v '^PASS' "$out" | sed 's/^/    /'
  fi
  rm -f "$out"
done
exit "$rc"
