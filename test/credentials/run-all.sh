#!/usr/bin/env bash
# The offline suites for scripts/sync-credentials.sh (issue #202; the copy
# moved into secrets.env.age on 2026-10-26), and for secrets-init, secrets-edit
# and secrets-doctor (secrets-commands.sh).
#   bash test/credentials/run-all.sh
# Each suite builds its own world under mktemp -d (scratch HOME, scratch age
# identity and secrets.env.age, scratch iCloud folder); nothing real is read
# or written and no network is needed.
set -u
cd "$(dirname "${BASH_SOURCE[0]}")" || exit 1
# Exit 77 = the suite could not run here (a tool it needs is missing): shown as
# SKIPPED, not a failure, and the runner then exits 77 unless something failed.
rc=0 skipped=0
for s in table.sh restore.sh pending.sh secrets-commands.sh; do
  printf '=== %-12s ' "$s"
  out=$(bash "$s" 2>&1); st=$?
  if [ "$st" -eq 0 ]; then printf 'GREEN  (%s)\n' "$(printf '%s\n' "$out" | tail -1)"
  elif [ "$st" -eq 77 ]; then skipped=1; printf 'SKIPPED  (%s)\n' "$(printf '%s\n' "$out" | grep -m1 SKIP | sed 's/^[[:space:]]*//')"
  else rc=1; printf 'RED\n%s\n' "$out" | sed 's/^/    /'; fi
done
[ "$rc" -ne 0 ] || [ "$skipped" -eq 0 ] || rc=77
exit "$rc"
