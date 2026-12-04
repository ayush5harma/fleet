#!/usr/bin/env bash
# The offline suite for scripts/retire-removed-tools.sh, which takes what the
# removed Window Fill, Moshi and twg left on a Mac that already had them.
#
#   bash test/retire-removed/run-all.sh
#
#   retire.sh   the real script against a scratch HOME with stubbed launchctl
#               and tccutil: every leftover goes, an agent still loaded is
#               booted out first and one that will not go keeps its files,
#               other hooks in the Codex and agy hook files survive, invalid
#               JSON and unrelated files are untouched, a second run is silent
#               and a Mac with none of it says nothing and calls nothing.
#
# No root, no network, and it cannot reach the real launchd domain or the real
# privacy database: the script uses those only when a seam names a stand-in or
# HOME is the account's own home.
set -u
cd "$(dirname "${BASH_SOURCE[0]}")" || exit 1
export PATH="/run/current-system/sw/bin:/etc/profiles/per-user/${USER:-$(id -un)}/bin:/usr/bin:/bin:/usr/sbin:/sbin"

ASSERTING="retire.sh logi.sh"
LOGDIR="$(mktemp -d)"
rc=0

for s in $ASSERTING; do
  printf '=== %-20s ' "$s"
  if bash "$s" > "$LOGDIR/$s.out" 2>&1; then
    printf 'GREEN  (%s)\n' "$(tail -1 "$LOGDIR/$s.out" | sed 's/^[[:space:]]*//')"
  else
    rc=1
    printf 'RED\n'
    sed 's/^/    /' "$LOGDIR/$s.out"
  fi
done

printf '\nfull output: %s\n' "$LOGDIR"
exit "$rc"
