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
# cdhash) wherever that bundle lives, and the row covers every later version.
# `claude-tcc path --refresh` answers the executable of the bundle to run, in
# one process.
#
# WHICH BUNDLE (2026-12-22, macOS 27.4). Anthropic's ClaudeCode.app, whose
# executable is a HARDLINK to the current version. That has a limit: macOS
# names a hardlinked program by whichever of its names the kernel holds, so a
# running session can turn into "2.1.354" when the next launch moves the link,
# and lose its grants until it is restarted. A bundle per version, whose
# executable has one name, avoids that and is an experiment, off unless the
# owner opts in: macOS killed one about an hour after it was built
# (claude-tcc's header has both measurements and the marker file).
#
# Every launcher and every headless caller needs this answer, and copies of
# "resolve it, bound it, fall back" would have drifted -- the same argument as
# lib/filing.sh and lib/messages.sh.
#
# IT NEVER FAILS A LAUNCH, AND NEVER HANGS ONE. Every failure answers `claude`
# and every caller can use that unchanged: no claude-tcc on this Mac, no
# bundle, an npm or Nix install with no versions/ tree, a `claude` shadowed
# earlier on PATH. The call is bounded at SC_CLAUDE_BIN_TIMEOUT seconds of wall
# clock, polled at 20 ms so the bound costs at most 20 ms on top of the call's
# own ~50 -- 60 s since 2026-12-22, from 10: the first launch of a version
# builds its bundle, whose two first runs alone took 5.6 s on an idle-ish Mac
# and are allowed 20 s each (claude-tcc) --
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
# bundle (where opted in) is pruned once it is old, unused and no process runs from it, and a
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

  local out bin p start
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
  start=$SECONDS
  while kill -0 "$p" 2>/dev/null && [ $(( SECONDS - start )) -le "${SC_CLAUDE_BIN_TIMEOUT:-60}" ]; do
    sleep 0.02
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
# ONLY FOR THE BUNDLE. sc_claude_bin answers a path ending this way only
# after claude-tcc verified the bundle's signature and that it starts; every
# other answer of it (a bare `claude`, a `versions/<x.y.z>` fallback, a Nix or
# npm install) has no stable identity of its own, and disclaiming for it would
# trade inherited grants for rows keyed to a path the next update deletes.
# The test is on the path's shape, so a per-version bundle passes it, and a
# caller that hands in another bundle's path gets the helper too; what identity
# that program then has is decided by macOS from its code signature, not by
# this test.
#
# CLAUDE_TCC_INHERIT=1 keeps the old behaviour for one launch or one shell
# (the session answers to whatever started it). SC_DISCLAIM_EXEC names the
# helper outright and, when set, is the only candidate: empty or not
# executable means none, which is how a test keeps the installed helper out.
# Without it: PATH, then the system profile, because launchd and activation
# run with a PATH that has neither (see the header above).
#
# THE IDENTITY APP INSTEAD (2026-12-28, sc.features.identities). Anthropic's
# bundle executable is a hardlink to the current version, and macOS names a
# hardlinked program by whichever of its names the kernel holds: rows called
# "2.1.354" and "2.1.358" appeared under Screen Recording on macOS 27.4,
# copies macOS made of the bundle's own grant for a file named by its version.
# "Claude Sessions" (lib/identity.sh, helpers/identity-host.c) is one file
# with one name that stays the session's parent, so the same call returns its
# executable in place of disclaim-exec and sets SC_CLAUDE_IDENTITY to the
# app's name, for a caller that reports which entry a session answers to. It
# does that only when the move was asked for
# (sc.identities.claude.claudeSessions), the app already holds every grant
# the system database records for Anthropic's entry
# (sc_identity_claude_ready says why) and the app has shown that it runs
# (sc_identity_usable: a damaged one would end the session as it starts), in
# the same cases as before: inside tmux, for the verified bundle. Anthropic's bundle
# stays untouched and stays the identity of Claude Code's own `--bg` path.
# With SC_DISCLAIM_EXEC set the app is not looked for: the caller named its
# helper.
sc_claude_disclaim() {
  local h
  SC_CLAUDE_DISCLAIM=""
  SC_CLAUDE_IDENTITY=""
  [ "${CLAUDE_TCC_INHERIT:-}" = 1 ] && return 0
  [ -n "${TMUX:-}" ] || return 0
  case "${1:-}" in
    */ClaudeCode.app/Contents/MacOS/claude) ;;
    *) return 0 ;;
  esac
  if [ -n "${SC_DISCLAIM_EXEC+x}" ]; then
    h="$SC_DISCLAIM_EXEC"
  else
    # shellcheck source=identity.sh
    declare -F sc_identity_exe >/dev/null || . "$(dirname "${BASH_SOURCE[0]}")/identity.sh" 2>/dev/null || true
    if declare -F sc_identity_usable >/dev/null && sc_identity_exe claude >/dev/null && sc_identity_claude_ready && h="$(sc_identity_usable claude)"; then
      SC_CLAUDE_DISCLAIM="$h"
      h="${h##*/}"
      # shellcheck disable=SC2034  # read by the caller, which sources this file
      SC_CLAUDE_IDENTITY="$h"
      return 0
    fi
    h="$(command -v disclaim-exec 2>/dev/null)" || h=""
    [ -n "$h" ] || h="/run/current-system/sw/bin/disclaim-exec"
  fi
  case "$h" in /*) ;; *) return 0 ;; esac
  # shellcheck disable=SC2034  # read by the caller, which sources this file
  [ -x "$h" ] && SC_CLAUDE_DISCLAIM="$h"
  return 0
}
