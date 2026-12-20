#!/usr/bin/env bash
# Attach to (or create) the durable Antigravity session shared by the local terminal and
# the phone. tmux supplies persistence.
#
# --account NAME runs that Google account's agy (scripts/agy-profile.sh) in its
# own tmux session, agy-NAME, so accounts never share a pane. Without it the
# session is the one it has always been: `agy` on the real home.
set -uo pipefail

_LIBDIR="$(dirname "$(readlink -f "${BASH_SOURCE[0]}" 2>/dev/null || echo "${BASH_SOURCE[0]}")")/lib"
[ -d "$_LIBDIR" ] || { _sc_r="${SC_SYSTEM_REPO:-}"
  [ -n "$_sc_r" ] || _sc_r="$(sed -n "s/^SC_SYSTEM_REPO='\(.*\)'$/\1/p" "${SC_PATHS_ENV:-/etc/system-config/paths.env}" 2>/dev/null | head -n 1 || true)"
  _LIBDIR="$_sc_r/scripts/lib"; }
[ -d "$_LIBDIR" ] || { echo "$(basename "$0"): cannot find scripts/lib (set SC_SYSTEM_REPO or run it from the checkout)" >&2; exit 1; }
# shellcheck disable=SC1091
. "$_LIBDIR/paths.sh"
unset _LIBDIR
sc_load_paths

dir=""
remote=0
account=""
while [ $# -gt 0 ]; do
  arg="$1"
  case "$arg" in
    --remote) remote=1 ;;
    --account)
      [ $# -ge 2 ] || { printf 'agy-session: --account needs a name\n' >&2; exit 2; }
      account="$2"; shift
      case "$account" in
        ''|[!a-z]*|*[!a-z0-9-]*) printf 'agy-session: %s is not an account name\n' "$account" >&2; exit 2 ;;
      esac
      ;;
    -h|--help)
      printf 'usage: agy-session [--remote] [--account NAME] [dir]\n\nAttach to the agy tmux session, creating it in dir (default: PWD).\n--account NAME uses that Google account (tmux session agy-NAME).\n'
      exit 0
      ;;
    -*) printf 'agy-session: unknown option %s\n' "$arg" >&2; exit 2 ;;
    *) [ -z "$dir" ] && dir="$arg" || { printf 'agy-session: too many directories\n' >&2; exit 2; } ;;
  esac
  shift
done

if [ "$remote" -eq 1 ]; then
  printf 'Attach to the `agy` tmux session over SSH or mosh from the phone.\n'
  printf 'Antigravity also has its own separate remote-control daemon (`agy remote-control start`).\n'
  exit 0
fi

if [ "${SC_ANTIGRAVITY_CLI:-0}" != "1" ]; then
  printf 'agy-session: this Mac does not declare the Antigravity CLI.\n' >&2
  exit 1
fi
if ! command -v agy >/dev/null 2>&1; then
  printf 'agy-session: agy is declared for this Mac but not on PATH; run nix-switch (or tools-update).\n' >&2
  exit 1
fi

[ -n "$dir" ] || dir="$PWD"
if [ ! -d "$dir" ]; then
  printf 'agy-session: %s is not a directory\n' "$dir" >&2
  exit 1
fi

# Start tmux in the login session first when called over ssh (Keychain;
# scripts/tmux-gui-server.sh).
command -v tmux-gui-server >/dev/null 2>&1 && tmux-gui-server
_BINDIR="$(dirname "$(readlink -f "${BASH_SOURCE[0]}" 2>/dev/null || echo "${BASH_SOURCE[0]}")")"
session=agy
runner=agy-session-run
[ -x "$_BINDIR/agy-session-run.sh" ] && runner="$_BINDIR/agy-session-run.sh"
if [ -n "$account" ]; then
  if ! command -v agy-profile >/dev/null 2>&1 && [ ! -x "$_BINDIR/agy-profile.sh" ]; then
    printf 'agy-session: --account needs agy-profile; run nix-switch.\n' >&2
    exit 1
  fi
  session="agy-$account"
  # env, not tmux -e: the variable has to reach agy-session-run on every tmux.
  exec tmux new-session -A -s "$session" -c "$dir" env "AGY_PROFILE=$account" "$runner" "$dir"
fi
exec tmux new-session -A -s "$session" -c "$dir" "$runner" "$dir"
