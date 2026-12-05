#!/usr/bin/env bash
# fleet-ask: how a launcher asks `fleet` a question without ever being slowed
# or stopped by the answer. Sourced by claude-launch, claude-task and
# agent-arm (fail open).
#
# A launcher that cannot get an answer behaves as it did before fleet
# existed, so every way of not getting one collapses into "not ready" or a
# non-zero status the caller treats as "carry on": no `fleet` on PATH, a
# `fleet pause` in force, a call that outruns its bound, status 1 (an internal
# error), status 2 (a command that does not exist yet) and output that is not
# a JSON object. Status 3 is the one non-zero answer that is information, not
# failure: the router says every candidate is on hold.
#
# The bound is 2 seconds by default (SC_FLEET_BOUND, whole seconds). A launcher
# is the wrong place to wait: `fleet route` reads a cache, so a healthy call
# is well under the bound, and one that is not healthy is better skipped than
# waited for. The bound costs nothing on top of a call that answers in time
# (see sc_fleet_bounded). Bash 3.2 syntax throughout, and safe under the caller's
# `set -e`: every status is read with `|| rc=$?`. This is sourced by launchers.

# sc_fleet_bounded <secs> <outfile> <cmd...>: run <cmd>, stdout into <outfile>,
# stderr discarded, stdin closed. Returns the command's status, 124 on the
# bound, 127 when it cannot be run. The pid is killed, not its group: `fleet`
# is one python process and bounds its own children.
#
# A watchdog kills the command at the bound and `wait` returns the moment the
# command ends (2026-12-05). The 50 ms poll this replaced charged every call up
# to 50 ms after it had already answered, 25 ms on average, twice per `claude`.
# The watchdog is ONE process (perl: sleep, then SIGKILL the command), so
# killing it when the command answers leaves nothing behind; a subshell
# around `sleep` orphaned the sleep when the kill landed before it was
# recorded. Without /usr/bin/perl the 50 ms poll is kept.
sc_fleet_bounded() {
  local secs="$1" out="$2" pid wd rc=0 n=0
  shift 2
  "$@" >"$out" 2>/dev/null </dev/null &
  pid=$!
  if [ ! -x /usr/bin/perl ]; then
    while kill -0 "$pid" 2>/dev/null; do
      if [ "$n" -ge "$((secs * 20))" ]; then
        kill -9 "$pid" 2>/dev/null
        wait "$pid" 2>/dev/null
        return 124
      fi
      sleep 0.05
      n=$((n + 1))
    done
    wait "$pid"
    return
  fi
  /usr/bin/perl -e 'select(undef, undef, undef, $ARGV[0]); kill 9, $ARGV[1]' "$secs" "$pid" \
    >/dev/null 2>&1 </dev/null &
  wd=$!
  wait "$pid" 2>/dev/null || rc=$?
  if kill -0 "$wd" 2>/dev/null; then
    kill "$wd" 2>/dev/null
    wait "$wd" 2>/dev/null || true
    return "$rc"
  fi
  wait "$wd" 2>/dev/null || true
  return 124
}

# sc_fleet_ready: 0 when fleet may be asked: it is on PATH, jq is there, and no
# `fleet pause` is in force. The pause is fleet's own flag file, which is
# tested here directly, the same file and the same default directory
# `common.paused()` and fleet-hook.sh use. Until 2026-12-05 this started
# `fleet pause --check`, a whole Python start (42-90 ms measured on the
# personal Mac) ahead of every `claude`, `claude-task` and agent-arm run, to
# answer what one stat answers. A fleet that is broken rather than paused is
# still caught: the next call (the route) fails and the caller carries on.
sc_fleet_ready() {
  command -v fleet >/dev/null 2>&1 || return 1
  command -v jq >/dev/null 2>&1 || return 1
  [ ! -e "${FLEET_STATE_DIR:-$HOME/.local/state/system-config/fleet}/paused" ]
}

# sc_fleet_json <outfile> <args...>: `fleet <args...> --json` into <outfile>.
# Returns 0 with a JSON object in the file, 3 with the router's hold object in
# it, and 1 for every other outcome (the file is then not to be trusted).
sc_fleet_json() {
  local out="$1" rc=0
  shift
  sc_fleet_bounded "${SC_FLEET_BOUND:-2}" "$out" fleet "$@" --json || rc=$?
  case "$rc" in 0|3) ;; *) return 1 ;; esac
  jq -e 'type == "object"' "$out" >/dev/null 2>&1 || return 1
  return "$rc"
}
