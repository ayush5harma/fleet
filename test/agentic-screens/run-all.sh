#!/usr/bin/env bash
# The offline suites for agent screens (agent-screen on AgenticScreens.app,
# the owner's agentic-screens).
#
#   bash test/agentic-screens/run-all.sh
#
#   install.sh   scripts/agentic-screens-install.sh with stub swift, codesign
#                and the real git against a local bare repository: the newest
#                commit (the pin file's without an answer) is built and signed
#                with the local identity, an unchanged one is not rebuilt, and
#                every way it can be skipped (no toolchain, no git, signing
#                deferred, a running session, a known-bad build) is exit 75
#                and never fatal.
#   wrapper.sh   scripts/agent-screen.sh with a stub shim: defaults,
#                overrides, pass-through, exit 3 when the tool is absent.
#   pending.sh   the `pending` items: the two grants (only while the app is
#                installed), the first selftest, a skipped install.
#   option.sh    sc.agenticScreens.repo is rendered into the paths file, and a
#                value that is not owner/name is refused (needs nix).
#
# No Safari, no display, no keychain, no network (file:// only): the real tool is never run
# (its `up`, `selftest` and `peek` create displays and Safari windows).
set -u
cd "$(dirname "${BASH_SOURCE[0]}")" || exit 1
export PATH="/run/current-system/sw/bin:/etc/profiles/per-user/${USER:-$(id -un)}/bin:/usr/bin:/bin:/usr/sbin:/sbin"

ASSERTING="install.sh wrapper.sh pending.sh option.sh"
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
