#!/usr/bin/env bash
#
# Runs the claude-session-title suite twice: under the bash on PATH, then under
# /bin/bash 3.2 (the one a hook gets when nothing else is on PATH, and the one
# the script's portability claim rests on). Offline: no network, no login.
#
#   bash test/session-title/run-all.sh
set -u
cd "$(dirname "${BASH_SOURCE[0]}")" || exit 1
rc=0
for sh in bash /bin/bash; do
  printf '=== title.sh under %s\n' "$sh"
  if bash title.sh "$sh" > "${TMPDIR:-/tmp}/session-title-suite.$$" 2>&1; then
    printf 'GREEN  (%s)\n' "$(tail -1 "${TMPDIR:-/tmp}/session-title-suite.$$")"
  else
    rc=1; printf 'RED\n'; grep -v '^PASS' "${TMPDIR:-/tmp}/session-title-suite.$$" | sed 's/^/    /'
  fi
done
rm -f "${TMPDIR:-/tmp}/session-title-suite.$$"
exit "$rc"
