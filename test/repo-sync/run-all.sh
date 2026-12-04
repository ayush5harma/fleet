#!/usr/bin/env bash
#
# The offline suite for the repository sync (issue #200).
#
#   bash test/repo-sync/run-all.sh
#
# clone-repos.sh builds its own world under `mktemp -d`: bare "origin"
# repositories, a scratch ~/Github, a scratch $HOME and manifest, and a fake
# `ssh` that answers like a Mac with no network. Nothing here reads or writes
# the real ~/Github, needs the network or root. It ASSERTS and exits non-zero
# on a failure, so this runner's exit status is its.
#
#   clone-repos.sh   behind and clean fast-forwards; dirty, diverged,
#                    mid-merge, detached and untracked branches are reported
#                    and untouched; a missing repo is cloned; offline is a
#                    skip, not a failure; a second run is a no-op; a failed
#                    clone leaves nothing behind; role and host scopes; the
#                    manifest checked at the boundary; --audit
set -u
cd "$(dirname "${BASH_SOURCE[0]}")" || exit 1
export PATH="/run/current-system/sw/bin:/etc/profiles/per-user/${USER:-$(id -un)}/bin:/nix/var/nix/profiles/default/bin:/usr/bin:/bin:/usr/sbin:/sbin"

LOGDIR="$(mktemp -d)"
rc=0
# Twice: under the Nix bash a switch uses, and under the stock /bin/bash 3.2
# bootstrap.sh runs on a fresh Mac.
n=0
for sh in bash /bin/bash; do
  s=clone-repos.sh n=$((n + 1)) log="$LOGDIR/clone-repos.$n.out"
  printf '=== %-20s %-10s ' "$s" "$sh"
  if SH="$sh" bash "$s" > "$log" 2>&1; then
    printf 'GREEN  (%s)\n' "$(tail -1 "$log")"
  else
    rc=1
    printf 'RED\n'
    sed 's/^/    /' "$log"
  fi
done
printf '\nfull output: %s\n' "$LOGDIR"
exit "$rc"
