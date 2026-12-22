#!/usr/bin/env bash
# sc_claude_bin: the ONE definition of which Claude Code executable anything on
# this fleet execs.
#
# WHY IT EXISTS. macOS TCC keys a bare executable by its ABSOLUTE PATH, and the
# native installer names every build after its version, so a grant answered by
# a session running `~/.local/share/claude/versions/2.1.278` is recorded under
# that name -- which is why the Full Disk Access pane listed rows called
# "2.1.261" and "2.1.273". A program in a bundle named `ClaudeCode.app`,
# signed by Anthropic, is recorded as "Claude Code" (identifier + Team ID, no
# cdhash) wherever that bundle lives, and the row survives every update.
# `claude-tcc path --refresh` answers the executable of the bundle to run, in
# one process.
#
# WHICH BUNDLE (2026-12-22, macOS 27.4). One per version,
# bundles/<x.y.z>/ClaudeCode.app in Claude Code's own directory, whose
# executable has exactly one name. Until that day the answer was Anthropic's
# ClaudeCode.app, whose executable is a HARDLINK to the current version, on
# the belief that a path with no version number in it was enough. It was not:
# macOS names a hardlinked program by whichever of its names the kernel holds,
# so a running session turned into "2.1.354" when the next launch moved the
# link, and lost its grants; one `stat` of the other name did the same with no
# update. The measurements and the build order are in claude-tcc's header.
# Anthropic's bundle is still the answer where no per-version one can be made.
#
# Five call sites need this answer (claude-launch, claude-team,
# claude-resume-compact, archive-conversation, mcp-auth-warm), and
# three copies of "resolve it, bound it, fall back" would have drifted -- the
# same argument as lib/filing.sh and lib/messages.sh.
#
# IT NEVER FAILS A LAUNCH, AND NEVER HANGS ONE. Every failure answers `claude`
# and every caller can use that unchanged: no claude-tcc on this Mac, no
# bundle, an npm or Nix install with no versions/ tree, a `claude` shadowed
# earlier on PATH. The call is bounded at SC_CLAUDE_BIN_TIMEOUT (10 s), polled
# at 20 ms so the bound costs at most 20 ms on top of the call's own ~50 --
# because `pending-setup.sh` already learned on this same binary that an
# unbounded read can hang for 35 minutes (the fresh-Mac guest), and here that
# would be a session start with no output and no way out but Ctrl-C, including
# one reached over mosh from the phone. It always returns 0, so a caller under
# `set -e` is safe.
#
# PATH IS NOT ASSUMED. Two of the callers run from activation or launchd,
# where home-manager's PATH is store-only -- no /usr/bin and no ~/.local/bin
# (the lesson in "home-manager's activation PATH is store-only" in the rule) --
# so a bare `command -v claude-tcc` would answer nothing there and the whole
# mechanism would silently do nothing. The probe is PATH, then the deployed
# absolute path, then this library's own sibling script, which is the store
# copy when the caller runs from the store and the clone when it runs from a
# checkout.
#
# THE MEMO ONLY REACHES A CALLER THAT DOES NOT USE `$( )` (PR #64 review). The
# answer is cached in SC_CLAUDE_BIN, but a command substitution is a SUBSHELL,
# so `x="$(sc_claude_bin)"` throws the cache away with the subshell every time.
# That is harmless where a script resolves once into a variable and reuses it
# (claude-launch, claude-team), and it is a real
# per-item cost where a loop calls the function again -- so a caller in that
# shape calls `sc_claude_bin >/dev/null` (a redirect is NOT a subshell) and
# reads SC_CLAUDE_BIN, which archive-conversation's titler does.
#
# IT IS DELIBERATELY NOT EXPORTED. A child process started much later -- a
# `claude-launch` run from inside a long-lived session -- must do its own
# refresh: an inherited path would pin that child to the bundle as it stood
# hours ago, which is the older-build failure this mechanism exists to prevent.
# The one caller that exports it on purpose, for the length of one command
# whose workers are separate processes, is `archive-conversation --backfill`,
# and it says so where it does it.
#
# AN ABSOLUTE ANSWER CAN GO STALE UNDER A LONG-LIVED CALLER, AND THAT IS THE
# CALLER'S JOB (PR #64 review). Both versioned answers go away: a per-version
# bundle is pruned once it is old, unused and no process runs from it, and a
# FALLBACK `~/.local/share/claude/versions/<x.y.z>` is deleted by the next
# update. A long-lived caller holding one would call a file that no longer
# exists and, with stderr dropped, report an empty fleet for ever. So
# a caller that keeps the answer re-checks `[ -x ]` before each use and drops back to
# the bare name, which is what it ran before this mechanism existed.

# Fills the ARRAY _SC_TCC_CMD with the command that runs claude-tcc, or
# returns 1. An array and not a string (PR #64 review): the sibling branch is
# two words, and a string would have been word-split at every space -- so a
# checkout or a $HOME containing one would have run `bash /Users/a`, printed
# nothing, and silently disabled the whole mechanism, with its stderr dropped
# by every caller so nothing would have said why.
_sc_claude_tcc_cmd() {
  local self sib
  _SC_TCC_CMD=()
  if command -v claude-tcc >/dev/null 2>&1; then _SC_TCC_CMD=(claude-tcc); return 0; fi
  if [ -x "$HOME/.local/bin/claude-tcc" ]; then _SC_TCC_CMD=("$HOME/.local/bin/claude-tcc"); return 0; fi
  self="$(dirname "$(readlink -f "${BASH_SOURCE[0]}" 2>/dev/null || echo "${BASH_SOURCE[0]}")")"
  sib="$self/../claude-tcc.sh"
  [ -r "$sib" ] && { _SC_TCC_CMD=(bash "$sib"); return 0; }
  return 1
}

sc_claude_bin() {
  [ -n "${SC_CLAUDE_BIN:-}" ] && { printf '%s\n' "$SC_CLAUDE_BIN"; return 0; }
  SC_CLAUDE_BIN="claude"

  local out bin p n=0
  _sc_claude_tcc_cmd || { printf '%s\n' "$SC_CLAUDE_BIN"; return 0; }
  out="$(mktemp "${TMPDIR:-/tmp}/sc-claude-bin.XXXXXX" 2>/dev/null)" \
    || { printf '%s\n' "$SC_CLAUDE_BIN"; return 0; }

  # The child gets its OWN PROCESS GROUP so the bound can take the whole tree
  # with it (PR #64 review; PR #40 taught this repo the same lesson through
  # `run_bounded` in lib/proc.sh). The named hazard here is a wedged
  # `codesign`, which is a GRANDchild: killing the pid alone leaves it running
  # past the timeout. `run_bounded` itself is not reused because it polls once
  # a second, and this call sits on the path of every session start, where 20
  # ms of granularity is the difference between a bound that costs nothing and
  # one that doubles the call.
  if [ -x /usr/bin/perl ]; then
    /usr/bin/perl -e 'setpgrp; exec {$ARGV[0]} @ARGV or exit 127' \
      "${_SC_TCC_CMD[@]}" path --refresh >"$out" 2>/dev/null &
  else
    "${_SC_TCC_CMD[@]}" path --refresh >"$out" 2>/dev/null &
  fi
  p=$!
  while kill -0 "$p" 2>/dev/null && [ "$n" -lt "$(( ${SC_CLAUDE_BIN_TIMEOUT:-10} * 50 ))" ]; do
    sleep 0.02; n=$((n + 1))
  done
  kill -9 -- "-$p" 2>/dev/null || kill -9 "$p" 2>/dev/null
  wait "$p" 2>/dev/null
  bin="$(cat "$out" 2>/dev/null)"
  rm -f "$out"
  [ -n "$bin" ] && [ -x "$bin" ] && SC_CLAUDE_BIN="$bin"

  printf '%s\n' "$SC_CLAUDE_BIN"
  return 0
}

# sc_claude_disclaim BIN -- sets SC_CLAUDE_DISCLAIM to the helper BIN should be
# started through, or to nothing. A caller then runs
#   exec ${SC_CLAUDE_DISCLAIM:+"$SC_CLAUDE_DISCLAIM"} "$BIN" ...
# so an empty answer is exactly the exec it ran before.
#
# WHY (2026-12-10). A bundle gives a privacy row its stable NAME; it does
# not decide WHOSE grants a session uses. A session answers to its responsible
# process, and inside tmux that is the tmux server, whoever started it: read
# from the privacy daemon's log on macOS 27.3 with tmux 3.8, a listing from a
# pane was attributed to `/nix/store/<hash>-tmux-3.8/bin/tmux` (ad hoc signed,
# a path the next rebuild replaces), for a server started by launchd, by an
# app that had exited and by an app still running alike. So in a pane neither
# the terminal's grants nor Claude Code's applied, and a grant made there was
# keyed to a store path. `disclaim-exec` (helpers/disclaim-exec.c) starts the
# bundle executable as its own responsible process: the same listing, from the
# same pane, was then attributed to `com.anthropic.claude-code` and allowed.
# One entry in System Settings, "Claude Code", for every session in a pane,
# whichever terminal, phone or agent opened it.
#
# ONLY INSIDE TMUX ($TMUX is set). That is the case that was measured broken.
# In a plain terminal window a session inherits the terminal's grants, which
# work and which the owner has already made: disclaiming there would trade
# them for a first prompt per service on the bundle, raised wherever the
# session happens to run, a phone included. Nothing was measured for a session
# over ssh or mosh outside tmux, so nothing is changed for it.
#
# ONLY FOR CLAUDE CODE'S BUNDLES: Anthropic's, and the per-version ones, both
# under Claude Code's own directory (CLAUDE_TCC_ROOT, the same test seam as
# claude-tcc's). sc_claude_bin answers one of those paths only after
# claude-tcc verified the signature and that it starts; every other answer of
# it (a bare `claude`, a `versions/<x.y.z>` fallback, a Nix or npm install)
# has no stable identity of its own, and disclaiming for it would trade
# inherited grants for rows keyed to a path the next update deletes.
#
# CLAUDE_TCC_INHERIT=1 keeps the old behaviour for one launch or one shell
# (the session answers to whatever started it). SC_DISCLAIM_EXEC names the
# helper outright and, when set, is the only candidate: empty or not
# executable means none, which is how a test keeps the installed helper out.
# Without it: PATH, then the system profile, because launchd and activation
# run with a PATH that has neither (see the header above).
sc_claude_disclaim() {
  local h v root="${CLAUDE_TCC_ROOT:-${HOME:-}/.local/share/claude}"
  SC_CLAUDE_DISCLAIM=""
  [ "${CLAUDE_TCC_INHERIT:-}" = 1 ] && return 0
  [ -n "${TMUX:-}" ] || return 0
  case "${1:-}" in
    "$root"/ClaudeCode.app/Contents/MacOS/claude) ;;
    "$root"/bundles/*/ClaudeCode.app/Contents/MacOS/claude)
      # `*` matches slashes too: exactly one version directory, and not a
      # build in progress (a dot name).
      v="${1#"$root"/bundles/}"
      case "${v%/ClaudeCode.app/Contents/MacOS/claude}" in ''|.*|*/*) return 0 ;; esac ;;
    *) return 0 ;;
  esac
  if [ -n "${SC_DISCLAIM_EXEC+x}" ]; then
    h="$SC_DISCLAIM_EXEC"
  else
    h="$(command -v disclaim-exec 2>/dev/null)" || h=""
    [ -n "$h" ] || h="/run/current-system/sw/bin/disclaim-exec"
  fi
  case "$h" in /*) ;; *) return 0 ;; esac
  # shellcheck disable=SC2034  # read by the caller, which sources this file
  [ -x "$h" ] && SC_CLAUDE_DISCLAIM="$h"
  return 0
}
