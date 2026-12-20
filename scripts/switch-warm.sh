#!/usr/bin/env bash
# Warm, off the switch's critical path, caches a later switch step would
# otherwise fill while everything waits. Each runs the command the switch runs
# later and lets that command's own cache decide; a failed warm-up costs the
# switch nothing.
#
# Usage:
#   switch-warm.sh brain                     refresh model-brain's daily Claude
#                                            probe if stale (bounded)
#   switch-warm.sh prebuild [--detach] <repo> <host> <built-rev>
#                                            build <repo>'s clean HEAD for <host>
#                                            so the NEXT switch finds it cached
#
# brain: claudeSettingsBase paid 7-21 s for the probe on the first switch of a
# day (9-16 Oct logs); started with the switch, it overlaps the update and build.
# prebuild: a relock commit is a new rev, so the next switch re-evaluated it
# (8-25 s) and rebuilt what embeds the rev (6-7 s); prebuilt, that build takes
# 0.1-0.3 s (scratch clone, 2026-10-21). The out-link roots the result against
# the switch's own GC and is replaced by the next prebuild. It builds only
# when HEAD differs from <built-rev>, the rev the switch built, in flake.lock
# alone: the code is then what this Mac just built, and the lock either the
# one it just activated (a relock commit: only the rev-named paths, ~17 on
# 2026-10-21) or origin's equal-or-newer one (whatever inputs moved there).
# relock-commit also rebases onto origin's new code; that HEAD is not built.
# And only with /nix above lib/nix-gc.sh's floor: this runs after the switch's
# own check, the daemon's auto-GC is off (performance.md), and a newer lock
# can be a nixpkgs bump.
set -uo pipefail

_SCRIPTDIR="$(cd "$(dirname "$(readlink -f "${BASH_SOURCE[0]}" 2>/dev/null || echo "${BASH_SOURCE[0]}")")" && pwd)"
_LIBDIR="$_SCRIPTDIR/lib"
[ -f "$_LIBDIR/proc.sh" ] || { _sc_r="${SC_SYSTEM_REPO:-}"
  [ -n "$_sc_r" ] || _sc_r="$(sed -n "s/^SC_SYSTEM_REPO='\(.*\)'$/\1/p" "${SC_PATHS_ENV:-/etc/system-config/paths.env}" 2>/dev/null | head -n 1 || true)"
  _LIBDIR="$_sc_r/scripts/lib"; }
[ -f "$_LIBDIR/proc.sh" ] || { echo "$(basename "$0"): cannot find scripts/lib (set SC_SYSTEM_REPO or run it from the checkout)" >&2; exit 1; }
# shellcheck source=lib/proc.sh
. "$_LIBDIR/proc.sh"
# shellcheck source=lib/nix-gc.sh
. "$_LIBDIR/nix-gc.sh"
unset _LIBDIR

STATE="${SWITCH_WARM_DIR:-$HOME/.cache/system-config/switch-warm}"
NIX="${SWITCH_WARM_NIX:-nix}"
BRAIN="${SWITCH_WARM_BRAIN:-$_SCRIPTDIR/model-brain.sh}"
# Empty: model-brain's own worst case (claude-bound), which follows the
# ranking; 510 s is that today (2 identities, 3 candidates, 60 s a probe) and
# stands in only when model-brain cannot say.
BRAIN_TIMEOUT="${SWITCH_WARM_BRAIN_TIMEOUT:-}"
BRAIN_TIMEOUT_FALLBACK=510
PREBUILD_TIMEOUT="${SWITCH_WARM_PREBUILD_TIMEOUT:-900}"

usage() { sed -n '7,12p' "$0" | sed 's/^# \{0,1\}//' >&2; exit 2; }

cmd_brain() {
  # The call claudeSettingsBase makes (hosts/common/home/claude.nix): its PATH
  # (`claude` lives in ~/.local/bin), and no CLAUDE_CONFIG_DIR, which a switch
  # started from a personal-identity session would otherwise pass on and
  # probe ~/.claude-personal first (review round 2, L4). The bound covers
  # model-brain's worst case, including a wait for activation's own probe
  # (both take the same lock), so the warm-up is never cut short mid-probe.
  local brain=(env -u CLAUDE_CONFIG_DIR PATH="$PATH:$HOME/.local/bin:/usr/bin:/bin:/usr/sbin:/sbin" bash "$BRAIN")
  local bound="$BRAIN_TIMEOUT"
  case "$bound" in ''|*[!0-9]*) bound=$("${brain[@]}" claude-bound 2>/dev/null </dev/null) ;; esac
  case "$bound" in ''|*[!0-9]*) bound=$BRAIN_TIMEOUT_FALLBACK ;; esac
  run_bounded "$bound" "${brain[@]}" claude-settings
}

# prebuild_skip <repo> <host> <why>: the one line a prebuild that does not
# run leaves, in its log and for the switch's output.
prebuild_skip() {
  printf '== %s prebuild %s of %s: skipped, %s\n' "$(date '+%Y-%m-%d %H:%M:%S')" "$2" "$1" "$3" >>"$STATE/prebuild.log"
  echo "switch-warm: not prebuilding $2: $3"
}

# prebuild_wanted <repo> <host> <built-rev>: succeed when the build is the
# one this is for (see the header), else log why not and fail.
prebuild_wanted() {
  local changed free
  changed=$(git -C "$1" diff --name-only "$3" HEAD -- 2>/dev/null) || changed="?"
  case "$changed" in
    flake.lock) ;;
    "")  prebuild_skip "$1" "$2" "HEAD is still the rev the switch built"; return 1 ;;
    "?") prebuild_skip "$1" "$2" "cannot compare HEAD with ${3:0:12}"; return 1 ;;
    *)   prebuild_skip "$1" "$2" "HEAD changes more than flake.lock since ${3:0:12} (code this Mac has not built)"; return 1 ;;
  esac
  free="$(nix_store_free_bytes)"
  case "$free" in
    ''|*[!0-9]*) prebuild_skip "$1" "$2" "free space on /nix is unknown"; return 1 ;;
  esac
  if [ "$free" -lt "$NIX_GC_FLOOR_BYTES" ]; then
    prebuild_skip "$1" "$2" "$(human_bytes "$free") free on /nix, under the $(human_bytes "$NIX_GC_FLOOR_BYTES") floor"
    return 1
  fi
}

cmd_prebuild() {
  local detach=0
  [ "${1:-}" = "--detach" ] && { detach=1; shift; }
  local repo="${1:-}" host="${2:-}" built="${3:-}"
  [ -n "$repo" ] && [ -n "$host" ] && [ -n "$built" ] || usage
  [ -f "$repo/flake.nix" ] || { echo "switch-warm: no flake.nix in $repo" >&2; exit 2; }
  case "$host" in *[!A-Za-z0-9._-]*) echo "switch-warm: bad host name: $host" >&2; exit 2 ;; esac
  # A commit id, never an option or a range: it goes to git as an argument.
  case "$built" in *[!0-9a-f]*) echo "switch-warm: not a commit id: $built" >&2; exit 2 ;; esac
  mkdir -p "$STATE" || exit 1
  prebuild_wanted "$repo" "$host" "$built" || return 0
  if [ "$detach" -eq 1 ]; then
    # A session of its own, so no controlling terminal: the switch that
    # started it exits at once, its terminal closing must not take the build
    # along, and sudo's tty ticket from the switch's root block must not
    # reach it (review round 2, L3). setpgrp only when setsid cannot (the
    # caller made it a group leader already). Stdio off the caller's pipe.
    /usr/bin/perl -e 'use POSIX (); POSIX::setsid() // setpgrp(0, 0); exec { $ARGV[0] } @ARGV or exit 127' \
      bash "${BASH_SOURCE[0]}" prebuild "$repo" "$host" "$built" </dev/null >/dev/null 2>&1 &
    echo "switch-warm: prebuilding $host in the background (log: $STATE/prebuild.log)"
    return 0
  fi
  # One at a time: two switches in a row must not stack two evaluations.
  if ! single_flight_lock "$STATE/prebuild.lock"; then
    echo "switch-warm: a prebuild is already running (pid ${SFL_PID:-?})"
    return 0
  fi
  trap 'single_flight_release "$STATE/prebuild.lock"' EXIT
  local s=$SECONDS rc=0 out="$STATE/prebuild.last" dirty
  cd "$repo" || return 1
  # Re-checked here, not only by the caller: an edit since the detach would
  # build a dirty tree no switch will ask for (untracked files are not in a flake).
  dirty=$(git status --porcelain --untracked-files=no 2>/dev/null) || dirty="not a git checkout"
  if [ -n "$dirty" ]; then
    prebuild_skip "$repo" "$host" "the tree is not clean"
    return 0
  fi
  # nice: the one CPU-bound warm-up, and it runs while the owner is back at work.
  bounded_capture "$PREBUILD_TIMEOUT" 2 "$out" nice -n 10 \
    "$NIX" build --out-link "$STATE/prebuild-result" ".#darwinConfigurations.$host.system" || rc=$?
  {
    printf '== %s prebuild %s of %s: rc=%s in %ss\n' "$(date '+%Y-%m-%d %H:%M:%S')" "$host" "$repo" "$rc" "$((SECONDS - s))"
    tail -n 20 "$out" 2>/dev/null
  } >>"$STATE/prebuild.log"
  rm -f "$out"
  # Bounded: one run a switch, kept for a look back, never a growing file.
  tail -n 400 "$STATE/prebuild.log" >"$STATE/prebuild.log.tmp" 2>/dev/null \
    && mv "$STATE/prebuild.log.tmp" "$STATE/prebuild.log"
  return "$rc"
}

cmd="${1:-}"; [ "$#" -gt 0 ] && shift
case "$cmd" in
  brain)    cmd_brain ;;
  prebuild) cmd_prebuild "$@" ;;
  *)        usage ;;
esac
