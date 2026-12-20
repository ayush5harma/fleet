# shellcheck shell=bash
# Run independent steps at the same time and report them in the order they
# were added. Source via:
#   . "$(dirname "$0")/lib/parallel.sh"
#
#   par_begin [max]               start a group; at most <max> steps run at
#                                 once (default $PAR_MAX, else 4)
#   par_step <name> <cmd> [args]  start <cmd> now, or as soon as a slot frees
#   par_end                       wait for every step, print each one's output
#                                 framed as "==> <name>" ... in the order the
#                                 steps were added, then return 0 when all
#                                 succeeded and 1 otherwise
#
#   par_abort                     stop the running steps, wait for them and
#                                 print the same report, an unfinished step
#                                 as "interrupted" (for a caller's INT, QUIT,
#                                 TERM or HUP trap)
#
# After par_end: PAR_FAILED lists the failed steps' names (", "-joined),
# PAR_WALL is the group's wall-clock seconds and PAR_SERIAL the sum of the
# steps' own seconds -- the difference is what running them together saved.
#
# Why: tools-update's vendor checks are independent network waits (#207: 123 s
# in series for toolbox, gcloud, AWS CLI and a 19 s block since removed on 22 Oct); together they cost
# the slowest. A step must not read the terminal (stdin is /dev/null) or depend
# on another step; anything sharing an install directory, a lock or the
# keychain belongs in one step. Output is buffered per step so the log reads
# step by step. Bash 3.2 compatible (no `wait -n`): activation runs /bin/bash.

PAR_MAX="${PAR_MAX:-4}"
PAR_DIR=""
PAR_N=0
PAR_PIDS=""
PAR_LIMIT=4
PAR_T0=0
PAR_FAILED=""
PAR_WALL=0
PAR_SERIAL=0

# par_begin [max]
par_begin() {
  PAR_LIMIT="${1:-$PAR_MAX}"
  case "$PAR_LIMIT" in ''|*[!0-9]*|0) PAR_LIMIT=4 ;; esac
  PAR_DIR="$(mktemp -d "${TMPDIR:-/tmp}/par.XXXXXX")" || return 1
  PAR_N=0 PAR_PIDS="" PAR_FAILED="" PAR_WALL=0 PAR_SERIAL=0
  PAR_T0=$SECONDS
}

# How many of PAR_PIDS are still running. Called inside $(...), so it can
# only count: a prune here would never reach the caller's PAR_PIDS.
_par_live() {
  local p n=0
  for p in $PAR_PIDS; do kill -0 "$p" 2>/dev/null && n=$((n + 1)); done
  echo "$n"
}

# par_step <name> <cmd> [args...]
par_step() {
  [ -n "$PAR_DIR" ] || { echo "par_step: par_begin was not called" >&2; return 2; }
  local name="$1"; shift
  while [ "$(_par_live)" -ge "$PAR_LIMIT" ]; do sleep 0.2; done
  PAR_N=$((PAR_N + 1))
  local i="$PAR_N" d="$PAR_DIR" jc=0
  printf '%s\n' "$name" >"$d/$i.name"
  printf '%s\n' "$SECONDS" >"$d/$i.start"
  # Each step leads a process group of its own, so par_abort can stop all of
  # it. Without one, an `&` job of a non-interactive shell starts with SIGINT
  # ignored, as does every curl, tar and installer under it: a Ctrl-C ended
  # the script and left the steps running at PPID 1 (PR #218 review round 2,
  # measured under bash 3.2 and 5). Job control for this one fork is what
  # gives the subshell its group (bash has no setpgid, and lib/proc.sh's perl
  # setpgrp-and-exec cannot run a shell function); it also starts the step
  # with SIGINT at its default. The group is never the terminal's foreground
  # one, so a step that read the tty would stop (SIGTTIN): steps must not.
  case $- in *m*) jc=1 ;; esac
  set -m
  (
    s=$SECONDS
    "$@" </dev/null >"$d/$i.out" 2>&1
    rc=$?
    printf '%s\n' "$((SECONDS - s))" >"$d/$i.secs"
    # Written last: its presence is what says the step finished.
    printf '%s\n' "$rc" >"$d/$i.rc"
  ) &
  PAR_PIDS="$PAR_PIDS $!"
  [ "$jc" -eq 1 ] || set +m
}

# _par_report [unfinished-word]: each step's output under "==> <name>" and its
# outcome, in the order the steps were added; sets PAR_FAILED and PAR_SERIAL
# and returns 1 when any step failed. A step with no exit status is reported
# with <unfinished-word> (default "FAILED (no exit status)") and counts as
# failed.
_par_report() {
  local i=1 name rc secs start failed=0 unfinished="${1:-FAILED (no exit status)}"
  while [ "$i" -le "$PAR_N" ]; do
    name="$(cat "$PAR_DIR/$i.name")"
    rc="$(cat "$PAR_DIR/$i.rc" 2>/dev/null)"
    secs="$(cat "$PAR_DIR/$i.secs" 2>/dev/null)"
    start="$(cat "$PAR_DIR/$i.start" 2>/dev/null)"
    case "$start" in ''|*[!0-9]*) start=$SECONDS ;; esac
    case "$secs" in ''|*[!0-9]*) secs=$((SECONDS - start)) ;; esac
    PAR_SERIAL=$((PAR_SERIAL + secs))
    # Under par_abort a status of 143 is the abort's own TERM: the step's
    # wrapper can outlive its command by a moment and still write the status
    # (measured 2026-12-14, an abort right after the step started: 1 run in 6
    # said "FAILED (exit 143)" instead of the unfinished word).
    if [ -n "${1:-}" ] && [ "$rc" = 143 ]; then rc=""; fi
    printf '==> %s\n' "$name"
    cat "$PAR_DIR/$i.out" 2>/dev/null
    case "$rc" in
      0)        printf '  [parallel] %s: %ss\n' "$name" "$secs" ;;
      ''|*[!0-9]*) printf '  [parallel] %s: %s after %ss\n' "$name" "$unfinished" "$secs" ;;
      *)        printf '  [parallel] %s: FAILED (exit %s) after %ss\n' "$name" "$rc" "$secs" ;;
    esac
    [ "$rc" = 0 ] || { PAR_FAILED="${PAR_FAILED:+$PAR_FAILED, }$name"; failed=1; }
    i=$((i + 1))
  done
  return "$failed"
}

# par_end
par_end() {
  [ -n "$PAR_DIR" ] || return 0
  local p failed=0
  for p in $PAR_PIDS; do wait "$p" 2>/dev/null; done
  PAR_PIDS=""
  # shellcheck disable=SC2034  # PAR_WALL: read by callers, not here
  PAR_WALL=$((SECONDS - PAR_T0))
  _par_report || failed=1
  rm -rf "$PAR_DIR"
  PAR_DIR=""
  return "$failed"
}

# Children first, then the parent: the fallback for a step that has no
# process group of its own, since killing only the subshell leaves its
# commands running at PPID 1 (measured: the step's `sleep` survived).
_par_kill_tree() {
  local c
  for c in $(/usr/bin/pgrep -P "$1" 2>/dev/null); do _par_kill_tree "$c"; done
  kill "$1" 2>/dev/null
}

# par_abort: TERM every running step's process group (anything a step started
# goes with it, even what has left its process tree), wait for the steps, and
# print the report. The report is built before the scratch directory goes and
# printed last: on a Ctrl-C in nix-switch the renderer reading this output has
# died of the same SIGINT, so the first write can be this shell's last.
par_abort() {
  [ -n "$PAR_DIR" ] || return 0
  local p report
  for p in $PAR_PIDS; do kill -TERM -- "-$p" 2>/dev/null || _par_kill_tree "$p"; done
  # bash 3.2 announces a job killed by a signal on the stderr of whatever it
  # is running when it reaps it; here that is this wait.
  for p in $PAR_PIDS; do wait "$p" 2>/dev/null; done
  PAR_PIDS=""
  report="$(_par_report interrupted)"
  rm -rf "$PAR_DIR"
  PAR_DIR=""
  printf '%s\n' "$report"
}
