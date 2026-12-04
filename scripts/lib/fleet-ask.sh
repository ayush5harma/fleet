#!/usr/bin/env bash
# fleet-ask: how a launcher asks `fleet` a question without ever being slowed
# or stopped by the answer. Sourced by claude-launch, claude-task and
# agent-arm (.claude/rules/fleet.md, rule 8: fail open).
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
# waited for. The poll is 50 ms so the bound costs at most 50 ms on top of the
# call itself. Bash 3.2 syntax throughout, and safe under the caller's
# `set -e`: every status is read with `|| rc=$?`. This is sourced by launchers.

# sc_fleet_bounded <secs> <outfile> <cmd...>: run <cmd>, stdout into <outfile>,
# stderr discarded, stdin closed. Returns the command's status, 124 on the
# bound, 127 when it cannot be run. The pid is killed, not its group: `fleet`
# is one python process and bounds its own children.
sc_fleet_bounded() {
  local secs="$1" out="$2" pid n=0 limit
  shift 2
  limit=$((secs * 20))
  "$@" >"$out" 2>/dev/null </dev/null &
  pid=$!
  while kill -0 "$pid" 2>/dev/null; do
    if [ "$n" -ge "$limit" ]; then
      kill -9 "$pid" 2>/dev/null
      wait "$pid" 2>/dev/null
      return 124
    fi
    sleep 0.05
    n=$((n + 1))
  done
  wait "$pid"
}

# sc_fleet_ready: 0 when fleet may be asked. `fleet pause --check` exits 0 while
# paused and 1 when not, so only a 1 is a go; anything else (missing, slow,
# broken) is not ready.
sc_fleet_ready() {
  local rc=0
  command -v fleet >/dev/null 2>&1 || return 1
  command -v jq >/dev/null 2>&1 || return 1
  sc_fleet_bounded "${SC_FLEET_BOUND:-2}" /dev/null fleet pause --check || rc=$?
  [ "$rc" -eq 1 ]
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
