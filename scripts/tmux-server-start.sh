#!/usr/bin/env bash
# tmux-server-start: bring the tmux server up if none answers, inside the tmux
# identity app where this Mac has one. What the "<label prefix>.tmux-server"
# launchd agent runs with sc.features.identities on (hosts/common/home/
# remote-shell.nix), at login and every five minutes, and what
# tmux-gui-server falls back on.
#
# WHY. A tmux server is its own responsible process for macOS privacy, so a
# command typed in a pane answers to the tmux binary in the Nix store: a path
# the next rebuild replaces, absent from every privacy list (measured
# 2026-12-27: no disk access in a pane). Started as the child of tmux.app
# (lib/identity.sh, helpers/identity-host.c) every pane answers to that app,
# which has one name, one icon and one signature.
#
# IT NEVER TOUCHES A RUNNING SERVER. One that answers ends this script at
# once, whoever started it and however: the owner's sessions live there. A
# server started the plain way keeps its old identity until it next starts
# (a restart of the Mac, or a `tmux kill-server` the owner chooses).
#
# Without the app (toggle off, not installed yet, no absolute tmux) it is
# `tmux start-server`, which is what the agent ran before. The same when the
# app does not bring a server up in five seconds: a phone session must not be
# left without one because an app failed to start.
#
# Seams (test/identities): TMUX_BIN, and those of lib/identity.sh.
set -uo pipefail

case "${1:-}" in
  -h | --help) echo "Usage: tmux-server-start   (starts the tmux server if none answers; never touches a running one)"; exit 0 ;;
  "") ;;
  *) echo "tmux-server-start: unknown argument: $1" >&2; exit 2 ;;
esac

TMUX_BIN="${TMUX_BIN:-tmux}"

server_up() {
  # `tmux ls` never starts a server. With one up and no sessions it prints
  # "no sessions"; without one, "no server running" (or "error connecting").
  local out
  out="$("$TMUX_BIN" ls 2>&1)" && return 0
  case "$out" in *"no sessions"*) return 0 ;; esac
  return 1
}

server_up && exit 0

_LIB="$(dirname "$(readlink -f "${BASH_SOURCE[0]}" 2>/dev/null || echo "${BASH_SOURCE[0]}")")/lib/identity.sh"
if [ -r "$_LIB" ]; then
  # shellcheck source=lib/identity.sh
  . "$_LIB"
  if sc_identity_tmux_start "$TMUX_BIN"; then
    n=0
    while [ "$n" -lt 50 ]; do
      server_up && exit 0
      sleep 0.1; n=$((n + 1))
    done
    echo "tmux-server-start: the tmux app did not bring a server up in 5 s; starting tmux the plain way" >&2
  fi
fi
exec "$TMUX_BIN" start-server
