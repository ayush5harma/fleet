#!/usr/bin/env bash
# Shared process-timing helpers. Source via:
#   . "$(dirname "$0")/lib/proc.sh"
# (same resolution precedent as scripts/lib/secrets.sh — see its header.)

# _bounded_stop <pid>: end a bounded call that hit its bound -- the whole
# process group (the child leads its own via setpgrp), then the pid, for the
# no-perl path and a child that never got its own group. BOUNDED_GRACE
# (seconds, default 0) sends SIGTERM first and waits that long, so a command
# with cleanup to do gets to do it: a SIGKILLed `git fetch` leaves
# objects/pack/tmp_* behind (clone-repos.sh, PR #213 review H1). Shared by
# all three bounded runners so they cannot drift apart again.
_bounded_stop() {
  local pid="$1" grace="${BOUNDED_GRACE:-0}" i=0
  case "$grace" in ''|*[!0-9]*) grace=0 ;; esac
  if [ "$grace" -gt 0 ]; then
    kill -TERM -- "-$pid" 2>/dev/null || kill -TERM "$pid" 2>/dev/null || true
    while [ "$i" -lt $((grace * 5)) ] && kill -0 "$pid" 2>/dev/null; do sleep 0.2; i=$((i + 1)); done
  fi
  kill -9 -- "-$pid" 2>/dev/null || true
  kill -9 "$pid" 2>/dev/null || true
}

# run_bounded <secs> <cmd> [args...]: wall-clock bound for a NON-INTERACTIVE
# EXECUTABLE. macOS ships no timeout(1), and an unattended launchd job that
# blocks on a wedged host command (sdkmanager, curl, adb) never runs again until
# someone notices. Returns the command's own exit status, or 124 if it had to be
# killed.
#
# TWO CONSTRAINTS THE PROCESS-GROUP KILL BELOW INTRODUCED (PR #40 delta review,
# both measured under a real pty; nothing in the tree is hurt by either today,
# and both are here so the next caller knows).
#
# (1) NON-INTERACTIVE. The child is put in its own process group, so it is no
#     longer in the terminal's FOREGROUND group: a child that reads /dev/tty is
#     STOPPED by SIGTTIN (`ps stat` = T) and then killed at the full bound
#     instead of prompting, and a Ctrl-C in the calling terminal -- SIGINT to
#     the caller's group -- never reaches it (measured: the child survived the
#     caller and ran to completion). So a bounded command must never prompt.
#     Callers never touch the tty. It also
#     means Ctrl-C during a nix-switch no longer stops cloudLayoutMigrate,
#     claudeHive or the hive-backup drive job.
# (2) AN EXECUTABLE, not a shell function. `perl … exec` needs something execvp
#     can run: a function returns 127 where the old code returned its own
#     status. Call sites use executables, not functions (measured 2026-09-20).
#
# THE BOUND KILLS THE PROCESS GROUP, NOT JUST THE WRAPPER (PR #40 review,
# 2026-09-20). Every caller here bounds a WRAPPER -- `env PATH=... bash
# script.sh`, `/bin/bash -c ...` -- and the thing that actually blocks is that
# wrapper's child: a tar, an rsync, a git clone. `kill -9 "$pid"` reaped only
# the wrapper, and the reviewer measured the consequence on the resilience
# hive tar: one second after run_bounded returned 124 the tar was still running
# and still writing into the snapshot, and the caller's EXIT trap could not
# fire after SIGKILL, so its single-flight lock was left naming a dead pid --
# the next run correctly reclaimed that stale lock and could then start a
# SECOND writer beside the orphan. The switch was bounded; the I/O was not.
# So the child is put in its own process group and the whole group is killed.
# /usr/bin/perl does it: `setpgrp` then `exec`, which this file already depends
# on for _sfl_symlink, and the indirect-object `exec {$ARGV[0]} @ARGV` forces
# execvp rather than a shell for a one-element list. Measured both ways against
# a wrapper whose grandchild outlives it: as it was, the grandchild survived;
# with the group kill (and equally with `set -m`, which was rejected only
# because it changes the CALLER's job-control state) it is gone. Exit-status
# pass-through and the stdout/stderr suppression were re-measured too (7, 0, 1,
# and nothing printed). Without perl it degrades to the old single-pid kill.
run_bounded() {
  local secs="$1"; shift
  if [ -x /usr/bin/perl ]; then
    /usr/bin/perl -e 'setpgrp; exec {$ARGV[0]} @ARGV or exit 127' "$@" >/dev/null 2>&1 &
  else
    "$@" >/dev/null 2>&1 &
  fi
  local pid=$!
  local n=0
  while kill -0 "$pid" 2>/dev/null; do
    if [ "$n" -ge "$secs" ]; then
      # The group first (the child is its own leader), then the pid, for the
      # no-perl path and for a child that somehow never got its own group.
      _bounded_stop "$pid"
      wait "$pid" 2>/dev/null; return 124
    fi
    sleep 1; n=$((n+1))
  done
  wait "$pid"
}

# stamp_age <file>: seconds since <file>'s mtime, or a very large number
# (the epoch, in effect) when it does not exist -- callers compare this
# against a staleness threshold without a separate existence check.
stamp_age() {
  printf '%s\n' "$(( $(date +%s) - $(/usr/bin/stat -f %m "$1" 2>/dev/null || echo 0) ))"
}

# dev_capture <serial> <timeout-secs> <poll-secs> <stderr-mode> <cmd> [args...]:
# an `adb -s <serial> shell` call bounded on wall clock, with its stdout
# captured and printed and its REAL exit status returned (124 if it had to be
# killed). run_bounded cannot stand in: it sends stdout to /dev/null, and using
# it where a capture was meant is what left device.id unwritten through seven
# armed runs (2026-09-06, the photo pipeline's sync).
# <poll-secs> empty = 1 s; a device call made tens of times per run passes 0.1,
# so the poll floor is not most of the runtime.
# <stderr-mode> "merge" folds the device's stderr into the captured output
# (the photo pipeline's setup shows it: patch-ramdisk reports its failures there);
# anything else, empty included, discards it.
# awk by absolute path in all three captures below: home-manager's activation
# PATH is store-only, and with a bare `awk` the step count came back empty
# there, `[ "$n" -ge "" ]` errored instead of being true, and the bound never
# fired (seen in the agyProfiles step of the 2026-11-30 switch: "awk: command
# not found", then "[: : integer expected" on every poll).
dev_capture() {
  local _ser="$1" _secs="$2" _poll="${3:-1}" _err="${4:-}"; shift 4
  local _out _pid _rc _n=0 _max
  _out="$(mktemp)"
  _max="$(/usr/bin/awk -v s="$_secs" -v p="$_poll" 'BEGIN { printf "%d", (p > 0 ? s / p : s) }')"
  # stdin from /dev/null: `adb shell` forwards its stdin to the device, and a
  # caller inside `while read ... done < list` lost the rest of its list to it
  # (2026-09-07: a push loop stopped after one file). The async rule does not
  # help there, since the loop's redirection is an explicit one.
  if [ "$_err" = merge ]; then
    ( adb -s "$_ser" shell "$@" >"$_out" 2>&1 </dev/null ) & _pid=$!
  else
    ( adb -s "$_ser" shell "$@" >"$_out" 2>/dev/null </dev/null ) & _pid=$!
  fi
  while kill -0 "$_pid" 2>/dev/null; do
    if [ "$_n" -ge "$_max" ]; then
      kill -9 "$_pid" 2>/dev/null; wait "$_pid" 2>/dev/null
      cat "$_out"; rm -f "$_out"; return 124
    fi
    sleep "$_poll"; _n=$((_n+1))
  done
  wait "$_pid"; _rc=$?
  cat "$_out"; rm -f "$_out"
  return "$_rc"
}

# single_flight_lock <path> [notice-fn]: take <path> as a lock and record this
# pid in it. A launchd job whose calendar firings missed during sleep all land
# on one wake can otherwise run twice over the same tree.
# 0 = held. 1 = another run owns it and is alive, its pid in $SFL_PID (the
# caller decides whether that is a skip or an error). 2 = the lock could not be
# taken at all. A lock whose pid is gone is reclaimed rather than left to block
# every later run; <notice-fn> is called with one line when that happens.
#
# The lock is a SYMLINK whose target is the pid (2026-09-19, the PR #22 delta
# review, N5). symlink(2) creates the name and its content in one step, so
# there is no moment when the lock exists without its pid; the earlier
# `mkdir <dir>` then `echo $$ > <dir>/pid` had one, and a racer reading the
# empty pid called the lock stale, removed it and ran beside its owner --
# exactly the two-starts-at-once case the lock is for. It goes through
# /usr/bin/perl because `ln -s` into an existing DIRECTORY creates the link
# inside it instead of failing. A directory lock left by the previous code
# (a run still in flight during the switch that installs this) is honoured:
# its pid file is read, and one with no pid yet counts as held for 10 s.
# Release with single_flight_release, which removes the lock only while it
# still names this pid, never a lock another run has since taken.
_sfl_symlink() { /usr/bin/perl -e 'symlink($ARGV[0], $ARGV[1]) or exit 1' "$1" "$2" 2>/dev/null; }
_sfl_owner() {   # _sfl_owner <path>: print the recorded pid, "" when none
  if [ -L "$1" ]; then readlink "$1" 2>/dev/null || true
  elif [ -d "$1" ]; then cat "$1/pid" 2>/dev/null || true
  fi
}
# kill(0) reports EPERM when a user observes a root-owned launchd process.
# That is still a live owner: treating it as stale would let nix-switch remove
# the root GC lock and run beside it. ps is readable for this purpose on macOS.
_sfl_pid_alive() {
  kill -0 "$1" 2>/dev/null && return 0
  /bin/ps -p "$1" -o pid= 2>/dev/null | /usr/bin/grep -q '[0-9]'
}
single_flight_lock() {
  local _dir="$1" _notice="${2:-}" _age
  SFL_PID=""
  _sfl_symlink "$$" "$_dir" && return 0
  [ -e "$_dir" ] || [ -L "$_dir" ] || return 2   # the symlink failed for another reason
  SFL_PID="$(_sfl_owner "$_dir")"
  if [ -n "$SFL_PID" ] && _sfl_pid_alive "$SFL_PID"; then return 1; fi
  if [ -z "$SFL_PID" ] && [ -d "$_dir" ] && [ ! -L "$_dir" ]; then
    _age=$(( $(/bin/date +%s) - $(/usr/bin/stat -f %m "$_dir" 2>/dev/null || echo 0) ))
    if [ "$_age" -lt 10 ]; then SFL_PID="?"; return 1; fi
  fi
  # Reclaiming is itself single-flight, through a second symlink: a run that
  # removed the stale lock and one that had read the same stale pid a moment
  # earlier and removed the NEW lock would both end up holding it (measured:
  # 20 contenders over one stale lock, 5 held at once when every reclaimer
  # renamed the lock aside and checked afterwards). Only the holder of
  # <path>.reclaim re-reads the owner and replaces a lock that is still stale;
  # every other run treats the lock as held. A reclaim lock whose own pid is
  # gone (a crash in these few lines) is dropped, and that run skips.
  local _r="$_dir.reclaim" _rp
  if ! _sfl_symlink "$$" "$_r"; then
    _rp="$(_sfl_owner "$_r")"
    if [ -n "$_rp" ] && ! _sfl_pid_alive "$_rp"; then rm -f "$_r"; fi
    return 1
  fi
  if [ "$(_sfl_owner "$_dir")" != "$SFL_PID" ]; then
    rm -f "$_r"; SFL_PID="$(_sfl_owner "$_dir")"; return 1
  fi
  [ -n "$_notice" ] && "$_notice" "reclaiming a stale lock (pid ${SFL_PID:-?} is gone)"
  if [ -L "$_dir" ]; then rm -f "$_dir"; else rm -rf "$_dir"; fi
  if _sfl_symlink "$$" "$_dir"; then rm -f "$_r"; return 0; fi
  rm -f "$_r"; SFL_PID="$(_sfl_owner "$_dir")"; return 1
}
# single_flight_release <path>: drop the lock if this run still owns it.
single_flight_release() {
  [ "$(_sfl_owner "$1")" = "$$" ] || return 0
  if [ -L "$1" ]; then rm -f "$1"; else rm -rf "$1"; fi
}

# bounded_capture <secs> <poll> <outfile> <cmd...>: like run_bounded, but the
# command's output is kept in <outfile> for the caller to read, stdin is
# /dev/null, and a timeout returns 124. Lifted from install-apps.sh (where it
# bounds xcodebuild) on 2026-09-20 after `pending` sat 35 minutes inside
# `claude-tcc status --porcelain` in the fresh-Mac guest: a check that reads a
# subprocess's output had no bound at all, and the switch and the proof
# waited on it. Any consumer of a subprocess's stdout uses this; run_bounded
# is for commands whose exit status is the whole answer.
#
# GROUP-KILLED, the same way run_bounded is (PR #40 review; see that
# function's header for the full reasoning) -- and re-fixed here the same
# way on 2026-09-20 (fm-task PR #59 review) after this copy was found to
# have fallen behind: a command that BACKGROUNDS a child and then either
# exits or hangs itself left that child alive at PPID 1, single-pid kill
# never reaching it. Reproduced against a wrapper shaped like a wedged `fm`
# call (backgrounds a long sleep, then hangs itself past the bound): before
# this fix the sleep outlived the bound; after it, the whole process group
# is killed and nothing survives. `run_bounded` and `bounded_capture` must
# not be allowed to drift apart on this again.
#
# A shell FUNCTION is run directly, without a process group of its own: perl
# can only exec a file, so a suite that stubs a tool as a function would have
# had the real one run instead (2026-12-22).
#
# BOUNDED_PID names the running child (its process group, with perl) for as
# long as the call lasts and is empty otherwise, so a caller's EXIT trap can
# kill the group when the CALLER is signalled mid-call: the poll loop only
# notices its own bound, and a caller killed by launchd would otherwise leave
# the child running at PPID 1 (nix-lowdisk-gc.sh, 2026-10-07).
# shellcheck disable=SC2034  # read by callers, not here
BOUNDED_PID=""
# shellcheck disable=SC2034  # BOUNDED_PID: read by callers, not here
bounded_capture() {
  local secs="$1" poll="${2:-1}" out="$3"; shift 3
  local pid n=0 max rc
  max="$(/usr/bin/awk -v s="$secs" -v p="$poll" 'BEGIN { printf "%d", (p > 0 ? s / p : s) }')"
  if [ -x /usr/bin/perl ] && ! declare -F "$1" >/dev/null; then
    /usr/bin/perl -e 'setpgrp; exec {$ARGV[0]} @ARGV or exit 127' "$@" >"$out" 2>&1 </dev/null &
  else
    "$@" >"$out" 2>&1 </dev/null &
  fi
  pid=$!
  BOUNDED_PID=$pid
  while kill -0 "$pid" 2>/dev/null; do
    if [ "$n" -ge "$max" ]; then
      _bounded_stop "$pid"
      wait "$pid" 2>/dev/null; BOUNDED_PID=""; return 124
    fi
    sleep "$poll"; n=$((n + 1))
  done
  wait "$pid"; rc=$?
  BOUNDED_PID=""
  return "$rc"
}

# bounded_capture_in <secs> <poll> <infile> <outfile> <cmd...>: bounded_capture
# with stdin connected to <infile> instead of /dev/null. Added 2026-09-20 for
# fm-task.sh, which must feed a prompt to `fm respond`/`fm count-tokens`
# without putting it on argv (visible to any local process through `ps` for
# the life of the call -- PR #59 review). <infile> is a real file, never a
# pipe or /dev/tty, so the "the child must never prompt" rule in run_bounded's
# header still holds: there is no interactive read to block on.
bounded_capture_in() {
  local secs="$1" poll="${2:-1}" in="$3" out="$4"; shift 4
  local pid n=0 max
  max="$(/usr/bin/awk -v s="$secs" -v p="$poll" 'BEGIN { printf "%d", (p > 0 ? s / p : s) }')"
  if [ -x /usr/bin/perl ]; then
    /usr/bin/perl -e 'setpgrp; exec {$ARGV[0]} @ARGV or exit 127' "$@" >"$out" 2>&1 <"$in" &
  else
    "$@" >"$out" 2>&1 <"$in" &
  fi
  pid=$!
  while kill -0 "$pid" 2>/dev/null; do
    if [ "$n" -ge "$max" ]; then
      _bounded_stop "$pid"
      wait "$pid" 2>/dev/null; return 124
    fi
    sleep "$poll"; n=$((n + 1))
  done
  wait "$pid"
}
