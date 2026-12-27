#!/usr/bin/env bash
#
# The offline suites for scripts/lib/disk-access.sh, which asks macOS about
# each protected location an enabled feature needs instead of asking for all
# of Full Disk Access.
#
#   bash test/disk-access/run-all.sh
#
#   library.sh    the table follows the toggles; readable, refused, absent,
#                 unanswered and unproven; what a gate may accept
#   consumers.sh  the switch's check, `pending`, bootstrap's gate and status
#                 row and `grant-fda` all go through the library, and the
#                 status reads of the privacy database say "cannot tell"
#
# Scratch directories and a stub `open` only: no real home, privacy database,
# System Settings, root or network.
set -u
cd "$(dirname "${BASH_SOURCE[0]}")" || exit 1
rc=0
for s in library.sh consumers.sh; do
  out="$(bash "$s" 2>&1)"; st=$?
  if [ "$st" -eq 0 ]; then
    printf 'PASS  %s  (%s)\n' "$s" "$(printf '%s\n' "$out" | tail -n 1)"
  else
    rc=1; printf 'FAIL  %s\n' "$s"; printf '%s\n' "$out" | sed 's/^/      /'
  fi
done
exit "$rc"
