#!/usr/bin/env bash
#
# The offline suites for the 2026-09-20 resilience-backup change (PR #40) and the
# 2026-11-30 move of the snapshot into each Mac's own Drive.
#
#   bash test/resilience/run-all.sh
#
# Each suite builds its own world under `mktemp -d` and point the scripts
# they exercise at it through those scripts' own documented overrides
# (SC_PATHS_ENV, RESILIENCE_DIR, HOME), so nothing here needs root, a Google
# account, an iCloud sign-in or the network, and no real cloud path is read or
# written. They run from any clone or worktree: each resolves the checkout
# from its own path. Both ASSERT and exit non-zero on a failure, so this
# runner's exit status is theirs.
#
#   hive-backup.sh      the seven states `--hive-only` can land in (no
#                       snapshot, unchanged, changed, repairing a weekly
#                       snapshot, an unreadable hive, the full run, a live
#                       lock) and the four regressions the PR #40 review
#                       found: an interrupted tar must leave the previous
#                       good archive byte-identical, a rename must not read
#                       as "unchanged", a stale-by-NAME snapshot must not be
#                       repaired in place, and an empty snapshot this run did
#                       not create must not be removed
#   destination.sh      where the snapshot lands per host role (each Mac's own
#                       Drive, never the shared iCloud), no ~/.mcp-auth tar, the
#                       old iCloud copies untouched, a snapshot root the agent
#                       cannot list, and --hive-only pruning past the window
#   unpublished.sh     a destination the weekly run cannot write: the artefacts are
#                       kept staged, the run says so and exits non-zero, and the
#                       switch's --hive-only pass publishes them (finding 9)
#   pending-report.sh   what `pending` says about a good snapshot, a
#                       small-but-good one, a stub, a missing hive tar, no
#                       snapshot at all, and a weekly run that failed for a
#                       reason that is not the hive -- plus "always exit 0"
#
# The one case that costs real time and disk is the interrupted tar: it writes
# 400 MB of incompressible data into the scratch hive so the tar is still
# running at a 2 s bound, then removes it. About ten seconds.
#
# What is NOT here, because it cannot be: a real `nix-switch` (the activation
# context is a launchd re-parenting, not this terminal -- see
# .claude/rules/clouds.md), the weekly launchd agent, and anything touching
# the real Drive or iCloud.
set -u
cd "$(dirname "${BASH_SOURCE[0]}")" || exit 1

# The suites call BSD tools by absolute path where it matters, but they also
# run plain tar, find and perl: seed a PATH that has both the Nix profile and
# /usr/bin, the way a login shell here does.
export PATH="/run/current-system/sw/bin:/etc/profiles/per-user/${USER:-$(id -un)}/bin:/usr/bin:/bin:/usr/sbin:/sbin"

SUITES="hive-backup.sh pending-report.sh destination.sh unpublished.sh"
LOGDIR="$(mktemp -d)"
rc=0

for s in $SUITES; do
  printf '=== %-22s ' "$s"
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
