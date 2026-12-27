#!/usr/bin/env bash
# identity-run KEY COMMAND [ARG...]: run COMMAND inside the identity app KEY
# (sc.identities), or by itself where that app is not installed.
#
# WHY. A launchd job is its own responsible process for macOS privacy, and
# home-manager starts every agent through /bin/sh, so each job that reads a
# protected folder answered to "sh" or "bash": no name the owner could grant
# anything to, and the nightly iCloud copy copied nothing for a week
# (measured 2026-12-27, macOS 27.4). Inside the `fleet` app the same job
# answers to "Fleet", with one icon and one signature, and what it may read is
# what that app was granted (`privacy grant`).
#
# The app's executable is helpers/identity-host.c: it stays as the parent of
# COMMAND, passes launchd's SIGTERM on and exits with COMMAND's status, so the
# job looks the same to launchd.
#
# It can only add the app, never take the job away: no table, no installed
# app, or a library that is not there, and this is `exec COMMAND`.
set -u

case "${1:-}" in
  -h | --help)
    echo "Usage: identity-run KEY COMMAND [ARG...]   (runs COMMAND inside the identity app KEY when it is installed, else by itself)"
    exit 0 ;;
  -*) echo "identity-run: unknown argument: $1" >&2; exit 2 ;;
esac
[ $# -ge 2 ] || { echo "usage: identity-run KEY COMMAND [ARG...]" >&2; exit 64; }
key="$1"; shift

_LIB="$(dirname "$(readlink -f "${BASH_SOURCE[0]}" 2>/dev/null || echo "${BASH_SOURCE[0]}")")/lib/identity.sh"
if [ -r "$_LIB" ]; then
  # shellcheck source=lib/identity.sh
  . "$_LIB"
  if exe="$(sc_identity_exe "$key")"; then
    exec "$exe" "$@"
  fi
fi
exec "$@"
