#!/usr/bin/env bash
#
# The offline suites for Claude Code's TCC identity: what every launch execs,
# and what is reported about the privacy rows macOS has already written.
#
#   bash test/claude-tcc/run-all.sh
#
# Same shape as test/claude-floor and test/resilience: each suite builds its
# own world under `mktemp -d`, nothing needs the network, a Claude account,
# root or a running session, and NOTHING reads or writes the real TCC
# database, the real ~/.local/share/claude or the real Claude Code binary.
# They run from any clone or worktree, each resolving the checkout from its
# own path.
#
# Both ASSERT, so this runner's exit status is theirs:
#   version-bundle.sh     the opt-in per-version bundles: off by default, a clone
#                         with one name, run at a plain path before it enters a
#                         bundle, left alone by an update, refused and marked
#                         when it does not start, two builds at once, pruning
#                         against a live process, status and grant, and the
#                         fallback on a volume that cannot clone (an HFS+
#                         image)
#   launch-exec.sh        the DEFAULT path (Anthropic's hardlinked bundle),
#                         claude-launch's exec target on every path it takes:
#                         the bundle rather than versions/<x.y.z>, the new
#                         version after an update moved the symlink, the
#                         naming and /color paths (driven under a real pty,
#                         since both are gated on `[ -t 0 ]`), and the three
#                         fallbacks that must never fail a launch -- no
#                         claude-tcc, an unverifiable bundle, and an install
#                         with no versions/ tree
#   call-sites.sh         the four OTHER scripts that start a Claude Code
#                         process -- claude-team,
#                         claude-resume-compact, mcp-auth-warm and
#                         the archive titler -- each driven for real against a
#                         stub that logs its own $0, with and without a
#                         bundle, plus the two "resolve once" claims counted
#                         from claude-tcc's own invocations and the launchd
#                         store-only PATH resolution run for real
#   prune-and-pending.sh  the dead/stale split in `status --porcelain`,
#                         `prune`'s report and that it changes NOTHING (the
#                         fixture database is compared by sha256 either side),
#                         and `pending`'s item appearing only when a row's
#                         binary is really gone
#   disclaim.sh           every launch of the verified bundle goes through
#                         `disclaim-exec` (so a session in a tmux pane answers
#                         to Claude Code, not to tmux) and nothing else does;
#                         the helper compiled from source keeps the pid, the
#                         arguments, the environment and the exit status
#   last-lookup.sh        every claude-tcc subcommand and every status-line
#                         refresh leaves the BUNDLE as the most recent name of
#                         the hardlinked binary, read through the real kernel
#                         (proc_pidpath of a fixture process started through a
#                         scratch bundle); SKIPs where that kernel behaviour or
#                         a non-system bash to copy is absent
#
#   privacy-pane.sh       the Accessibility pane's name in every hint (claude-tcc
#                         status/grant, pending's Mail filing item), on both
#                         sides of the macOS 27.0 and 27.3 boundaries, through
#                         the SC_MACOS_VERSION seam
#
# Each suite sources guard.sh, which ends it if the directory it would treat
# as Claude Code's own is inside the real home.
#
# What is NOT here, because it cannot be: a real TCC row. One appears only
# when a human answers a prompt or clicks a pane, and it cannot be removed
# from a script at all (tccutil takes a bundle id; SIP owns the database), so
# the claim that a grant made from now on is named "Claude Code" rests on the
# exec path proved here plus the bundle's requirement string, which
# `claude-tcc status` reads on the real Mac.
set -u
cd "$(dirname "${BASH_SOURCE[0]}")" || exit 1

# The suites call BSD tools by absolute path where it matters, but they also
# run plain sqlite3, awk and sed: seed a PATH that has both the Nix profile
# and /usr/bin, the way a login shell here does.
export PATH="/run/current-system/sw/bin:/etc/profiles/per-user/${USER:-$(id -un)}/bin:/usr/bin:/bin:/usr/sbin:/sbin"

ASSERTING="version-bundle.sh launch-exec.sh call-sites.sh disclaim.sh prune-and-pending.sh last-lookup.sh privacy-pane.sh tmp-sweep.sh"
LOGDIR="$(mktemp -d)"
# Exit 77 = the suite could not run here (a tool it needs is missing): shown as
# SKIPPED, not a failure, and the runner then exits 77 unless something failed.
rc=0 skipped=0

for s in $ASSERTING; do
  printf '=== %-22s ' "$s"
  bash "$s" > "$LOGDIR/$s.out" 2>&1; st=$?
  if [ "$st" -eq 0 ]; then
    printf 'GREEN  (%s)\n' "$(tail -1 "$LOGDIR/$s.out")"
  elif [ "$st" -eq 77 ]; then
    skipped=1; printf 'SKIPPED  (%s)\n' "$(grep -m1 SKIP "$LOGDIR/$s.out" | sed 's/^[[:space:]]*//')"
  else
    rc=1
    printf 'RED\n'
    sed 's/^/    /' "$LOGDIR/$s.out"
  fi
done

[ "$rc" -ne 0 ] || [ "$skipped" -eq 0 ] || rc=77
exit "$rc"
