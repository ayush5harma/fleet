#!/usr/bin/env bash
# tmux-gui-server: make sure the tmux server runs in this Mac's login (Aqua)
# session before an SSH client creates a session in it.
#
# WHY (measured 2026-10-26 on the work Mac, from an SSH client on the iPhone and over a
# loopback ssh): a process started from an SSH login cannot read the login
# Keychain, and Claude Code keeps its login there. `claude auth status` in a
# plain ssh shell answered `"loggedIn": false`; the same command in a pane that
# an ssh client created inside a tmux server STARTED FROM THE MAC answered
# `"loggedIn": true`. Every pane is a child of the tmux server, so what decides
# it is which context started the server, not which client asked for the pane.
# So `claude-session` typed on a phone with no server running started one in
# the ssh context, and Claude Code inside it said "Not logged in".
#
# The launchd agent "<label prefix>.tmux-server" (hosts/common/home/
# remote-shell.nix) starts the server at login in the GUI domain, and
# tmux.conf's `exit-empty off` keeps it alive with no sessions. This script is
# the fallback for the gap (the server was killed, or never came up): over ssh
# with no server, it kickstarts that agent and waits for the socket. It never
# fails the caller: the worst case is the old behaviour, and it says so.
#
# AND IN A LOCAL TERMINAL, WHERE THIS MAC HAS THE TMUX APP (2026-12-28,
# sc.features.identities). The server a local `tmux new-session` starts by
# itself is its own responsible process for macOS privacy, keyed to a store
# path. So with the tmux identity app installed and no server answering, the
# server is started inside the app first (lib/identity.sh), and the session
# the caller is about to make lands in it. Over ssh nothing changes here: the
# agent's own starter (tmux-server-start.sh) does the same thing in the login
# session. A server that answers is never touched, however it was started.
# Without the app a local terminal is left alone, without even a probe, as
# before.
set -uo pipefail

TMUX_BIN="${TMUX_BIN:-tmux}"
LAUNCHCTL="${LAUNCHCTL:-/bin/launchctl}"

server_up() {
  # `tmux ls` never starts a server. With one up and no sessions it prints
  # "no sessions"; without one, "no server running" (or "error connecting").
  local out
  out="$("$TMUX_BIN" ls 2>&1)" && return 0
  case "$out" in *"no sessions"*) return 0 ;; esac
  return 1
}

# Only an ssh login lacks the Keychain; a local terminal starts a good server,
# and needs this script only for the app.
if [ -z "${SSH_CONNECTION:-}" ]; then
  _LIB="$(dirname "$(readlink -f "${BASH_SOURCE[0]}" 2>/dev/null || echo "${BASH_SOURCE[0]}")")/lib/identity.sh"
  [ -r "$_LIB" ] || exit 0
  # shellcheck source=lib/identity.sh
  . "$_LIB"
  sc_identity_exe tmux >/dev/null || exit 0
  server_up && exit 0
  sc_identity_tmux_start "$TMUX_BIN" || exit 0
  # Three seconds: past that the caller's own tmux starts a server the plain
  # way, which is what it did before there was an app.
  n=0
  while [ "$n" -lt 30 ]; do
    server_up && exit 0
    sleep 0.1; n=$((n + 1))
  done
  exit 0
fi

server_up && exit 0

# The agent's label is the owner's prefix (hosts/owner.nix) plus
# ".tmux-server". The prefix reaches a script through paths.env; without it
# (a Mac not switched since the prefix moved there) nothing is guessed.
PATHS_ENV="${SC_PATHS_ENV:-/etc/system-config/paths.env}"
if [ -z "${SC_LABEL_PREFIX:-}" ] && [ -r "$PATHS_ENV" ]; then
  # shellcheck disable=SC1090
  SC_LABEL_PREFIX="$(. "$PATHS_ENV" 2>/dev/null; printf '%s' "${SC_LABEL_PREFIX:-}")"
fi
if [ -z "${SC_LABEL_PREFIX:-}" ]; then
  printf 'tmux-gui-server: no SC_LABEL_PREFIX from %s (run nix-switch once);\n' "$PATHS_ENV" >&2
  printf 'tmux-gui-server: starting it from ssh, so Claude Code in it will not see its Keychain login\n' >&2
  exit 0
fi
LABEL="$SC_LABEL_PREFIX.tmux-server"

if ! "$LAUNCHCTL" kickstart "gui/$(id -u)/$LABEL" >/dev/null 2>&1; then
  printf 'tmux-gui-server: no login session to start tmux in (is anyone logged in at the Mac?);\n' >&2
  printf 'tmux-gui-server: starting it from ssh, so Claude Code in it will not see its Keychain login\n' >&2
  exit 0
fi
# Three seconds, as before; eight where the tmux identity app is installed.
# The agent's starter (tmux-server-start.sh) gives a hosted server five
# seconds and then starts tmux the plain way, still in the login session: an
# ssh login that gave up at three would start its own server, without the
# Keychain, a moment before the good one came (reviewed 2026-12-28).
ticks=10
_LIB="$(dirname "$(readlink -f "${BASH_SOURCE[0]}" 2>/dev/null || echo "${BASH_SOURCE[0]}")")/lib/identity.sh"
if [ -r "$_LIB" ]; then
  # shellcheck source=lib/identity.sh
  . "$_LIB"
  ! sc_identity_exe tmux >/dev/null || ticks=27
fi
n=0
while [ "$n" -lt "$ticks" ]; do
  server_up && exit 0
  sleep 0.3; n=$((n + 1))
done
printf 'tmux-gui-server: %s did not bring tmux up; continuing from ssh\n' "$LABEL" >&2
exit 0
