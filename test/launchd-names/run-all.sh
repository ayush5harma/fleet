#!/usr/bin/env bash
# Every launchd job under its own name (hosts/common/launchd-names.nix and
# home/launchd-names.nix):
#
#   bash test/launchd-names/run-all.sh
#
#   scripts.sh  the launcher, its install and cleanup, the plist rewrite, on
#               scratch directories.
#   wiring.sh   what a real host declares, by evaluating the flake.
#
# checks.<system>.launchd-names builds a generation from the locked
# home-manager and fails when its layout moves.
set -u
D="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
rc=0
for f in scripts wiring; do
  st=0; bash "$D/$f.sh" || st=$?
  [ "$st" -eq 0 ] || { [ "$rc" -eq 1 ] || rc="$st"; [ "$st" -eq 77 ] || rc=1; }
done
exit "$rc"
