#!/usr/bin/env bash
#
# The offline suite for fm-task.sh and the bounded_capture fix its review
# forced (scripts/lib/proc.sh). No real `fm` binary, no Drive mount, no
# network -- everything here is a stub on a scratch PATH or a direct call
# into the library function.
#
#   bash test/fm-task/run-all.sh
#
# Asserts (counts PASS/FAIL, exits non-zero on a failure); this runner's
# exit status is its own.
set -u
cd "$(dirname "${BASH_SOURCE[0]}")" || exit 1
export PATH="/run/current-system/sw/bin:/etc/profiles/per-user/${USER:-$(id -un)}/bin:/nix/var/nix/profiles/default/bin:/usr/bin:/bin:/usr/sbin:/sbin"

LOGDIR="$(mktemp -d)"
s="bounded-capture.sh"
printf '=== %-20s ' "$s"
if bash "$s" > "$LOGDIR/$s.out" 2>&1; then
  printf 'GREEN  (%s)\n' "$(tail -1 "$LOGDIR/$s.out")"
  rc=0
else
  rc=1; printf 'RED\n'; sed 's/^/    /' "$LOGDIR/$s.out"
fi

rm -rf "$LOGDIR"
exit "$rc"
