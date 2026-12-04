#!/usr/bin/env bash
#
# The offline suites for the 2026-09-20 Messages backup.
#
#   bash test/messages-backup/run-all.sh
#
# Both suites build their own world under `mktemp -d` and point the scripts
# they exercise at it through those scripts' own documented overrides
# (SC_PATHS_ENV, MESSAGES_BACKUP_DIR, MESSAGES_SOURCE_DIR, HOME), so nothing
# here needs root, Full Disk Access, a Google account, an iCloud sign-in or the
# network, and no real Messages folder or cloud path is read or written. They
# run from any clone or worktree: each resolves the checkout from its own path.
# Both ASSERT and exit non-zero on a failure, so this runner's exit status is
# theirs.
#
#   copy.sh            the first copy and its verification, the extension
#                      split (media excluded, an unknown extension KEPT), the
#                      change stamp and the rename hole it has to close, the
#                      prune by NAME, a source that cannot be read (TCC), a
#                      corrupt source publishing nothing, the export's
#                      incremental window and its cap, and a live lock
#   pending-report.sh  what `pending` says about a fresh copy, a copy older
#                      than eight days, no copy at all, a host that does not
#                      declare the job, a Mac with no Messages data and an
#                      unmounted destination -- plus "always exit 0"
#
# The exporter is a STUB on PATH that records its argv: the suite asserts the
# window and the format that were asked for, which is the part this repo owns.
# What the real imessage-exporter does with them is proved by running it, once,
# against the real database -- see the PR.
#
# What is NOT here, because it cannot be: a real `nix-switch` (the activation
# context is a launchd re-parenting, not this terminal -- see
# .claude/rules/clouds.md), the weekly launchd agent, and anything touching the
# real ~/Library/Messages or the real Drive.
set -u
cd "$(dirname "${BASH_SOURCE[0]}")" || exit 1

# The suites call BSD tools by absolute path where it matters, but they also
# run plain find, sqlite3 and perl: seed a PATH that has both the Nix profile
# and /usr/bin, the way a login shell here does.
export PATH="/run/current-system/sw/bin:/etc/profiles/per-user/${USER:-$(id -un)}/bin:/usr/bin:/bin:/usr/sbin:/sbin:/nix/var/nix/profiles/default/bin${PATH:+:$PATH}"
# The Nix profile and the CALLER's own PATH are appended, not prepended, so the
# base above still decides which `date`, `ls` and `stat` the suites get (BSD
# where it matters) while the two cases that need a binary this base does not
# carry can still find one: `nix` (the activation-PATH case lifts its PATH from
# a built generation) and `imessage-exporter` (the real-binary path checks).
# Without this the runner reported five SKIPs on a Mac that had both, which is
# how they were being counted as passes in the first place (PR #49 delta
# review). A genuinely absent binary still skips, and a skip is reported apart
# from the green count.

SUITES="copy.sh pending-report.sh"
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
