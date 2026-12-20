#!/usr/bin/env bash
#
# The offline suites for the archive backfill: `archive-conversation
# --backfill` and `--artifacts-from`.
#
#   bash test/archive-backfill/run-all.sh
#
# Each suite builds its own world under `mktemp -d` and points the script at it
# through that script's own environment overrides (ARCHIVE_DRIVE_DIR,
# ARCHIVE_ARTIFACTS_DIR, ARCHIVE_STATE_DIR, ARCHIVE_TITLER_DIR, SC_PATHS_ENV
# and a scratch HOME), so nothing here reads the real session files, the real
# ledger or either Google Drive, and no network, Drive mount or Claude login is
# needed. `claude` and `artifact-url` are stubs under the scratch home's
# ~/.local/bin, which sc_seed_path puts ahead of the system directories.
#
# Every suite ASSERTS (counts PASS/FAIL and exits non-zero on a failure); this
# runner's exit status is theirs. The ones that run the script run twice, the
# second time under macOS's /bin/bash 3.2 (see the loop at the bottom).
#
#   backfill.sh        the ledger (idempotence, and re-archiving a session
#                      that grew), every skip rule (a file still being
#                      written, the session the command runs inside, the
#                      nested titler's own sessions, an empty file, the
#                      symlinked second identity), the missing-artifact
#                      record, --dry-run, and LAYOUT EQUALITY: the same
#                      fixture through the backfill and through the hook's
#                      own worker, compared name and body
#   artifacts-from.sh  the hand-import: naming by the page's own <title> and
#                      by the fast model when it has none, idempotence, a
#                      changed page re-copied, a NEWER target left alone, the
#                      sidecar both with and without a deployed viewer,
#                      --dry-run
#   roots.sh           both session roots: a REAL ~/.claude-personal/projects
#                      beside ~/.claude/projects (both archived, both
#                      ledgered) and the normal symlinked one (each session
#                      archived exactly once)
#   defer.sh           a run that cannot LIST the artifacts folder (what a
#                      launchd agent meets on a Drive folder, 2026-10-21):
#                      sessions with an Artifact call wait unarchived and
#                      unledgered, the rest are archived, and the next run
#                      that can list it archives them without a " (2)" copy
#   survey.sh          the batched survey: every skip rule side by side, the
#                      cwd shortcut's fallbacks, and a no-op over 400 session
#                      files, timed (printed, not asserted)
#   activation-gate.sh the one assertion that is not offline: the switch's
#                      --archive-backfill job is queued on a "full" host, NOT
#                      on an "artifacts-only" one, read off the evaluated
#                      configuration with the mode flipped by extendModules.
#                      It evaluates the flake, so it needs nix and sees only
#                      TRACKED files; it SKIPs rather than passing when the
#                      evaluation cannot run.
#
# What is NOT here, because it cannot be: a real Drive write, a real `claude
# -p` title call (the model is stubbed, so no suite asserts what a real title
# looks like), and the switch-time activation entry, which is proved by
# running the command it wraps.
set -u
cd "$(dirname "${BASH_SOURCE[0]}")" || exit 1

# The suites call BSD tools by absolute path where it matters, but they also
# run plain jq and mktemp: seed a PATH that has both the Nix profile and
# /usr/bin, the way a login shell here does.
export PATH="/run/current-system/sw/bin:/etc/profiles/per-user/${USER:-$(id -un)}/bin:/nix/var/nix/profiles/default/bin:/usr/bin:/bin:/usr/sbin:/sbin"

LOGDIR="$(mktemp -d)"
# Exit 77 = the suite could not run here (a tool it needs is missing): shown as
# SKIPPED, not a failure, and the runner then exits 77 unless something failed.
rc=0 skipped=0

# run_suite <suite> <label> [AB_BASH]: one suite, its verdict on one line.
run_suite() {
  printf '=== %-20s %-10s ' "$1" "$2"
  AB_BASH="${3:-}" bash "$1" > "$LOGDIR/$1.$2.out" 2>&1; st=$?
  if [ "$st" -eq 0 ]; then
    printf 'GREEN  (%s)\n' "$(tail -1 "$LOGDIR/$1.$2.out")"
    grep '^  TIME' "$LOGDIR/$1.$2.out" | sed 's/^  /    /'
  elif [ "$st" -eq 77 ]; then
    skipped=1; printf 'SKIPPED  (%s)\n' "$(grep -m1 SKIP "$LOGDIR/$1.$2.out" | sed 's/^[[:space:]]*//')"
  else
    rc=1; printf 'RED\n'; sed 's/^/    /' "$LOGDIR/$1.$2.out"
  fi
}

# Every suite that runs the script runs it twice: under the Nix bash the
# switch's activation uses, and under /bin/bash, macOS's 3.2 -- what the
# archive-backfill launchd agent gets from `#!/usr/bin/env bash` on launchd's
# minimal PATH. AB_BASH is read by lib.sh's ab_run.
for s in backfill.sh artifacts-from.sh roots.sh defer.sh survey.sh; do
  run_suite "$s" bash
  run_suite "$s" bash-3.2 /bin/bash
done
run_suite activation-gate.sh nix

rm -rf "$LOGDIR"
[ "$rc" -ne 0 ] || [ "$skipped" -eq 0 ] || rc=77
exit "$rc"
