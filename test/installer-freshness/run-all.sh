#!/usr/bin/env bash
#
# The offline suite for fetch-installers' up-to-date decision (2026-09-21).
#
#   bash test/installer-freshness/run-all.sh
#
# A stub `curl` first on PATH answers the HEAD with a canned Microsoft
# redirect chain, HOME and APPS_ROOT are scratch, and every run is --dry-run:
# no network, no /Applications, no root, nothing downloaded. The suite ASSERTS
# and exits non-zero on a failure, so this runner's exit status is its.
#
#   up-to-date.sh   the five states a `direct` entry can be in -- the record
#                   stale with the installed build current, stale with the
#                   installed build BEHIND, stale with the bundle gone, the
#                   fingerprint matching, and no record at all
#   interruption.sh a queued verifier's child exits and queue scratch is
#                   removed after cancellation, on macOS and Nix Bash
#
# Proved against a broken implementation before it was trusted: making
# `installed_build_in_url` return 0 for any record turned 5 of the 11
# assertions red, cases 2 and 3 among them.
set -u
cd "$(dirname "${BASH_SOURCE[0]}")" || exit 1

export PATH="/run/current-system/sw/bin:/etc/profiles/per-user/${USER:-$(id -un)}/bin:/usr/bin:/bin:/usr/sbin:/sbin"

SUITES="up-to-date.sh url-version.sh interruption.sh"
LOGDIR="$(mktemp -d)"
rc=0

for s in $SUITES; do
  printf '=== %-16s ' "$s"
  if bash "$s" > "$LOGDIR/$s.out" 2>&1; then
    printf 'GREEN  (%s)\n' "$(tail -1 "$LOGDIR/$s.out")"
  else
    rc=1
    printf 'RED\n'
    sed 's/^/    /' "$LOGDIR/$s.out"
  fi
done

printf '\nfull output: %s\n' "$LOGDIR"
exit "$rc"
