#!/usr/bin/env bash
#
# The offline suites for the 2026-09-20 "every nix-switch updates everything"
# change.
#
#   bash test/switch-updates/run-all.sh
#
# Both suites build their own world under `mktemp -d` -- scratch git
# repositories, a scratch $HOME, a scratch flake whose only input is another
# local git repository -- so nothing here needs root, the network, a Google
# account, the system profile or a real switch. Both ASSERT and exit non-zero
# on a failure, so this runner's exit status is theirs.
#
#   relock-push-default.sh  pushing is off by default (2026-12-13): on only with
#                      SC_RELOCK_PUSH=1 (paths.env or the environment) or
#                      --push, and --no-push beats both
#   relock-commit.sh   the whole decision table of scripts/relock-commit.sh:
#                      lock unchanged / changed, tree clean / dirty / with a
#                      STAGED second file / with untracked files, branch main
#                      or not, origin reachable or not, --no-push, --dry-run,
#                      no checkout at all -- plus the two guarantees it owes,
#                      that the commit holds flake.lock ALONE and that nothing
#                      is pushed that was not asked for -- and, since
#                      2026-10-21, the rejected push: rebased onto the moved
#                      origin/main and retried once, or left local with a
#                      `pending` marker (both Macs relocked, other local work);
#                      and that a local ref named origin/main, a replace ref,
#                      a graft or a hook-staged file never gets a human
#                      commit pushed
#   self-sync.sh       the checkout fast-forward nix-switch starts with: only
#                      on a clean main tracking origin and strictly behind;
#                      every other state one warning line, nothing changed;
#                      judged against refs/remotes/origin/main as stored
#   output-layer.sh    the output layer (#199): fake terminal vs pipe, the summary,
#                      the step policy, offline fallback (F8), red failures (F9),
#                      the activation marker (F21)
#   root-block-owned.sh  root executes only a root-owned copy of the switch's
#                      root script, compared with a digest taken from memory:
#                      a block changed before or during the copy is refused
#                      and removed, on the terminal path and the dialog path
#   build-out-memory.sh   the built closure's path is captured in memory, never
#                         read back from a file the user can rewrite
#   min-free-override.sh  the client-side `min-free = 0` is sent only while
#                      the daemon's own file lacks it (an untrusted Nix user's
#                      daemon ignores it with a warning on every call)
#   switch-steps.sh    which flag combinations make nix-switch run the
#                      external-tools step (the 24h cache came OFF that path),
#                      that a FAILED BUILD restores flake.lock and names the
#                      input that had moved, that a failed or interrupted
#                      activation restores it too and a working one keeps it
#                      (through fixtures/fake-sudo: nothing runs as root), that
#                      a Ctrl-C during the input update or tools-update ends
#                      the run (fixtures/swallow-int, which handles SIGINT the
#                      way nix does), that the installed symlink defers to
#                      the checkout's driver, that a checkout behind origin is
#                      fast-forwarded and handed to the pulled script once,
#                      numbered as one run, and that the Repos step's report
#                      (fixtures: a clone-repos stub) reaches the summary
#   checkout-guard.sh  only the declared clone or one of its worktrees is run
#                      without --this-checkout (review r3, M2); the root
#                      block takes the store copy of etc-preflight (M3)
#
#   stale-warnings.sh  a `--no-update` run warns that the nixpkgs pin last moved
#                      over 7 days ago (SC_SWITCH_STALE_DAYS; 0 is off) and that
#                      a newer Determinate Nix is out, bounded at 5 s and silent
#                      when it cannot ask; a plain run says neither and asks
#                      nothing (2026-12-22)
#
# What is NOT here, because it cannot be: a real `nix-switch` (it activates a
# system profile as root), a real push to the real origin, and tools-update
# itself -- PR #68 owns its per-tool blocks.
set -u
cd "$(dirname "${BASH_SOURCE[0]}")" || exit 1

# The suites call BSD tools by absolute path where it matters, but they also
# run plain git, nix and touch: seed a PATH that has the Nix profile, the
# Determinate daemon's own bin and /usr/bin, the way a login shell here does.
export PATH="/run/current-system/sw/bin:/etc/profiles/per-user/${USER:-$(id -un)}/bin:/nix/var/nix/profiles/default/bin:/usr/bin:/bin:/usr/sbin:/sbin"

SUITES="relock-commit.sh relock-push-default.sh self-sync.sh switch-steps.sh render-contract.sh root-block-owned.sh build-out-memory.sh min-free-override.sh output-layer.sh checkout-guard.sh stale-warnings.sh"
LOGDIR="$(mktemp -d)"
rc=0

for s in $SUITES; do
  printf '=== %-20s ' "$s"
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
