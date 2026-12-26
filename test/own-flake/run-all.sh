#!/usr/bin/env bash
# The upkeep commands in a flake of one's own (template/starter/), and the
# same commands unchanged in a fork of fleet (2026-12-26).
#
#   bash test/own-flake/run-all.sh
#
#   switch.sh    nix-switch: what is built, whose scripts run before and after
#                activation, --dry-run, the worktree rule; a fork as before
#   commands.sh  the layout helper, self-sync (no origin, a bundle origin),
#                relock-commit, clone-repos, nix-check, pending, secrets and
#                the copies in ~/.local/bin
#
# Everything is built under mktemp -d with stub nix and sudo: no real switch,
# root, network, keychain, $HOME or checkout. 77 = a case was skipped.
set -u
cd "$(dirname "${BASH_SOURCE[0]}")" || exit 1
rc=0
for s in switch.sh commands.sh; do
  echo "#### $s"
  bash "./$s"; st=$?
  case "$st" in 0) ;; 77) [ "$rc" -eq 1 ] || rc=77 ;; *) rc=1 ;; esac
done
exit "$rc"
