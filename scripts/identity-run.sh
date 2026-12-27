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
# IT CAN ONLY ADD THE APP, NEVER TAKE THE JOB AWAY. COMMAND runs by itself,
# exactly as before, when there is no table, no installed app or no library;
# when the app does not yet hold what the job needs (sc_identity_granted: a
# job that works today must not move into an app nobody has granted anything
# to); and when the app does not run or was not built to run COMMAND
# (sc_identity_usable: a damaged app is killed as it starts, and with only
# `[ -x ]` in front of it this printed nothing and exited 137, reviewed
# 2026-12-28). The last case says so on stderr, which is the job's log, and
# `pending` shows it.
set -u

case "${1:-}" in
  -h | --help)
    echo "Usage: identity-run KEY COMMAND [ARG...]   (runs COMMAND inside the identity app KEY once that app runs and holds its grants, else by itself)"
    exit 0 ;;
  -*) echo "identity-run: unknown argument: $1" >&2; exit 2 ;;
esac
[ $# -ge 2 ] || { echo "usage: identity-run KEY COMMAND [ARG...]" >&2; exit 64; }
key="$1"; shift

_LIB="$(dirname "$(readlink -f "${BASH_SOURCE[0]}" 2>/dev/null || echo "${BASH_SOURCE[0]}")")/lib/identity.sh"
if [ -r "$_LIB" ]; then
  # shellcheck source=lib/identity.sh
  . "$_LIB"
  if sc_identity_exe "$key" >/dev/null && sc_identity_granted "$key" && exe="$(sc_identity_usable "$key" "$@")"; then
    exec "$exe" "$@"
  fi
fi
exec "$@"
