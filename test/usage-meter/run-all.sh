#!/usr/bin/env bash
#
# The offline suite for the 2026-09-21 "Claude Meter" -> "Usage Meter" rename.
#
#   bash test/usage-meter/run-all.sh
#
# The rename itself is declarative and `nix flake check` proves it. What
# cannot be proved that way is the one imperative part: the order in which the
# old app and the old launchd agent are retired, where getting it wrong leaves
# the Mac with no meter at all.
#
#   retire.sh   the real scripts/usage-meter-retire.sh against a scratch
#               APPS_ROOT and a STUBBED launchctl: the old app and agent go
#               only once the new app is built AND its agent is loaded; a
#               failed build or an unloaded new agent leaves both alone; the
#               input's own compatibility alias symlink is left for build.sh
#               to keep rewriting; the build workdir the RENAME orphaned is
#               swept while the current one is left alone; a second run is
#               silent; and a scratch APPS_ROOT with the REAL launchctl is
#               refused outright, which is the trap measured against the
#               input's own `install.sh --uninstall-legacy` that night
#
# OFFLINE and side-effect-free: no root, no network, and it cannot reach the
# real /Applications or the real launchd domain -- the last case above is what
# proves that rather than asserts it.
#
# What is NOT here, because only the live Mac can answer it:
#   - that the built bundle really carries CFBundleIdentifier
#     local.<owner>.usage-meter (read back with PlistBuddy on a real run)
#   - that launchd really keeps the usage-meter label running
#   - that the collector really returns a `codex` section
set -u
cd "$(dirname "${BASH_SOURCE[0]}")" || exit 1

# The suite calls id, mktemp, grep, sed and printf; seed a PATH with both the
# Nix profile and /usr/bin, the way a login shell here does.
export PATH="/run/current-system/sw/bin:/etc/profiles/per-user/${USER:-$(id -un)}/bin:/usr/bin:/bin:/usr/sbin:/sbin"

ASSERTING="retire.sh"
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
