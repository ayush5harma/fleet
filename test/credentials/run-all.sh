#!/usr/bin/env bash
# The offline suites for scripts/sync-credentials.sh (issue #202; the copy
# moved into secrets.env.age on 2026-10-26).
#   bash test/credentials/run-all.sh
# Each suite builds its own world under mktemp -d (scratch HOME, scratch age
# identity and secrets.env.age, scratch iCloud folder); nothing real is read
# or written and no network is needed.
set -u
cd "$(dirname "${BASH_SOURCE[0]}")" || exit 1
rc=0
for s in table.sh restore.sh pending.sh; do
  printf '=== %-12s ' "$s"
  if out=$(bash "$s" 2>&1); then printf 'GREEN  (%s)\n' "$(printf '%s\n' "$out" | tail -1)"
  else rc=1; printf 'RED\n%s\n' "$out" | sed 's/^/    /'; fi
done
exit "$rc"
