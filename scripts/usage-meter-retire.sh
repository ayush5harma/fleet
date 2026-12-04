#!/usr/bin/env bash
# Retire the pre-rename "Claude Meter" once "Usage Meter" has taken over.
#
# The app upstream was renamed on 2026-09-21 (the usage-meter input, af871e1):
# new bundle "Usage Meter.app", new executable UsageMeter, new bundle id
# local.<user>.usage-meter, new launchd label NEW_LABEL below.
# tools-update.sh builds the new one; this removes the old one, and ONLY once
# the new one is demonstrably in place, so no run of this can leave the Mac
# with neither meter in the menu bar.
#
# THE MEASURED TRAP THIS EXISTS TO AVOID (2026-09-21): the input's own
# `install.sh --uninstall-legacy` sandboxes its FILE removals behind APP_DIR /
# BIN_DIR but nothing sandboxes its `launchctl bootout` -- the launchd domain
# is the real user's whatever those are set to -- so running it against a
# scratch directory to check the file logic still stopped the meter that was
# running. That is why this script does not call install.sh at all, why the
# launchd tool is its own overridable seam (SC_LAUNCHCTL), and why an
# APPS_ROOT pointed away from /Applications with the REAL launchctl still in
# place is REFUSED rather than run (see the sandbox guard below).
#
# Idempotent and quiet: it reports each removal exactly once, because once the
# thing is gone the branch that reports it cannot be taken again. A run with
# nothing to do prints nothing and exits 0. It never fails its caller.
#
# Overrides, for the offline suite (test/usage-meter/) only:
#   APPS_ROOT     the directory holding the two bundles (default /Applications)
#   SC_LAUNCHCTL  the launchd tool (default /bin/launchctl)
#   SC_LAUNCHAGENTS_DIR  the agent plist directory (default ~/Library/LaunchAgents)
#   SC_LABEL_PREFIX, SC_PATHS_ENV  the label prefix, or the paths.env to read
#                 it from (below)
set -uo pipefail

APPS_DIR="${APPS_ROOT:-/Applications}"
# Absolute by default: this runs from tools-update.sh, which home-manager's
# activation calls under a store-only PATH where a bare `launchctl` does not
# resolve at all (the 2026-09-12 lesson in .claude/rules/claude-code.md).
LAUNCHCTL="${SC_LAUNCHCTL:-/bin/launchctl}"

# Both agents run under this Mac's own label prefix (hosts/owner.nix,
# rendered as SC_LABEL_PREFIX in paths.env; services.nix builds the new
# agent's label from the same value). Until 2026-12-04 it was typed here
# (issue #363); the old agent's label is one of the past, a literal that
# equalled the prefix when the prefix was first declared (2026-12-03).
# Without a prefix nothing is retired: see below the sandbox guard.
PATHS_ENV="${SC_PATHS_ENV:-/etc/system-config/paths.env}"
PREFIX="${SC_LABEL_PREFIX:-}"
if [ -z "$PREFIX" ] && [ -r "$PATHS_ENV" ]; then
  # shellcheck disable=SC1090
  PREFIX="$(. "$PATHS_ENV" 2>/dev/null; printf '%s' "${SC_LABEL_PREFIX:-}")"
fi

NEW_APP="$APPS_DIR/Usage Meter.app"
NEW_BIN="$NEW_APP/Contents/MacOS/UsageMeter"
NEW_LABEL="$PREFIX.usage-meter"
OLD_APP="$APPS_DIR/Claude Meter.app"
OLD_LABEL="$PREFIX.claude-meter"
DOMAIN="gui/$(id -u)"
OLD_PLIST="${SC_LAUNCHAGENTS_DIR:-$HOME/Library/LaunchAgents}/$OLD_LABEL.plist"

say() { printf '  %s\n' "$*"; }

# ── The sandbox guard ────────────────────────────────────────────────────────
# A test that moves the FILES to a scratch directory but leaves the launchd
# tool alone would stop the real agent on the real Mac. Refuse that shape
# outright rather than trusting a caller to remember both halves.
if [ "$APPS_DIR" != "/Applications" ] && [ "$LAUNCHCTL" = "/bin/launchctl" ]; then
  say "refusing: APPS_ROOT is $APPS_DIR but launchctl is the real one -- a bootout would hit the live agent"
  exit 0
fi

# No prefix (a hand run on a Mac not switched since the prefix moved to
# paths.env): neither guard below can be answered, so nothing is retired.
# Silent unless the old app is still here, like the guards.
if [ -z "$PREFIX" ]; then
  if [ -e "$OLD_APP" ]; then
    say "no SC_LABEL_PREFIX from $PATHS_ENV (a switch renders it) -- leaving Claude Meter alone"
  fi
  exit 0
fi

agent_loaded() { "$LAUNCHCTL" print "$DOMAIN/$1" >/dev/null 2>&1; }

# ── The two guards, in order ─────────────────────────────────────────────────
# Both are about the END STATE, not about what this run did: a build that
# succeeded hours ago and an agent launchd has been running since login are
# exactly as good as ones this switch produced.
if [ ! -x "$NEW_BIN" ]; then
  # Silent unless there is something old still here to worry about, so a Mac
  # that never had either meter says nothing.
  if [ -e "$OLD_APP" ] || agent_loaded "$OLD_LABEL"; then
    say "Usage Meter is not built yet -- leaving Claude Meter alone"
  fi
  exit 0
fi
if ! agent_loaded "$NEW_LABEL"; then
  if [ -e "$OLD_APP" ] || agent_loaded "$OLD_LABEL"; then
    say "the $NEW_LABEL agent is not loaded yet -- leaving Claude Meter alone"
  fi
  exit 0
fi

# ── Retire ───────────────────────────────────────────────────────────────────
# The agent first: a bundle removed from under a KeepAlive'd launchd job is a
# crash loop, where a booted-out job is simply gone.
#
# `bootout` is asked only when `print` says the label is really loaded, so the
# normal case (already retired, or a Mac that never ran it) is one read and no
# line of output -- which is what makes "reported once" true without a stamp
# file to keep in step.
if agent_loaded "$OLD_LABEL"; then
  if "$LAUNCHCTL" bootout "$DOMAIN/$OLD_LABEL" >/dev/null 2>&1; then
    say "retired the $OLD_LABEL agent"
  else
    say "could not boot out $OLD_LABEL -- leaving its app and plist intact"
    exit 0
  fi
fi

# A hand-restored legacy plist can differ from home-manager's old symlink, so
# setupLaunchAgents skips its deletion. On the personal Mac (2026-09-21) that left both
# jobs running after the first renamed switch. Remove only a plist that names
# this exact old label AND binary, after the old job is no longer loaded; a
# file reused for another purpose is left for its owner.
if [ -f "$OLD_PLIST" ]; then
  plist_label="$(/usr/bin/plutil -extract Label raw -o - "$OLD_PLIST" 2>/dev/null || true)"
  plist_program="$(/usr/bin/plutil -extract ProgramArguments.2 raw -o - "$OLD_PLIST" 2>/dev/null || true)"
  if [ "$plist_label" = "$OLD_LABEL" ]; then
    case "$plist_program" in
      *'/Applications/Claude Meter.app/Contents/MacOS/ClaudeMeter'*)
        if rm -f "$OLD_PLIST"; then say "removed the retired $OLD_LABEL plist"; fi
        ;;
    esac
  fi
fi

# The bundle. A SYMLINK at this path is the input's own compatibility alias,
# which its build.sh writes beside every build (verified in that repo's
# build.sh, 2026-09-21) so a hard-coded pre-rename path still resolves for one
# release. Removing it would be a fight nothing wins -- gone on this run,
# back on the next build, reported every time -- so only a REAL directory,
# which is the old application itself, is taken.
if [ -d "$OLD_APP" ] && [ ! -L "$OLD_APP" ]; then
  if rm -rf "$OLD_APP"; then
    say "removed $OLD_APP (replaced by Usage Meter.app)"
  else
    say "could not remove $OLD_APP -- remove it by hand"
  fi
fi

# ── The build workdir the RENAME orphaned ────────────────────────────────────
# `sc_src_workdir` (scripts/lib/src.sh) retires a side project's older copies
# by sweeping "$root/$name-"*, keyed by the project's NAME -- so a rev bump
# cleans up after itself and a NAME change never does. Renaming claude-meter
# to usage-meter therefore strands ~/.cache/system-config/src/claude-meter-*
# for good (176K on this Mac, measured 2026-09-21). Small, but the sweep in
# src.sh exists because "the cache grows a full tree per rev forever" is the
# failure it was written against, and a name change is the one case it cannot
# see.
#
# Behind the same two guards as everything above, although this is only a
# rebuildable cache: a run that declined to retire the meter has no business
# tidying up after a rename that has not happened yet on this Mac. A rollback
# to the previous generation costs it one rebuild -- `sc_src_workdir` makes a
# fresh copy and sets SC_SRC_FRESH -- which is a rebuild, not a failure.
#
# The root is SC_SRC_CACHE, the override src.sh itself reads, so the suite can
# point this at a scratch directory; without that, running the suite on a real
# Mac would delete that Mac's own copy. A literal glob, so it is a silent
# no-op once it has run.
for stale in "${SC_SRC_CACHE:-$HOME/.cache/system-config/src}"/claude-meter-*; do
  [ -d "$stale" ] || continue
  rm -rf "$stale" && say "removed the orphaned build copy $stale"
done

# NOT removed here, deliberately, and each for its own reason:
#
#   ~/.local/bin/claude-meter-stats -- deliberately kept for ONE release
#   (hosts/common/home/services.nix says why): it is home-manager's too, and
#   it now points at the input's compatibility shim, which execs the real
#   usage-meter-stats. An installed generation that has not taken this switch
#   yet still reads that path.
#
#   ~/.cache/claude-meter -- the collector migrates it to ~/.cache/usage-meter
#   itself, on its first run, and it holds the one thing here that cannot be
#   re-fetched (the usage history the graph draws).
exit 0
