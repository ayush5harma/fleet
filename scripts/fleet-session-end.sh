#!/bin/bash
# fleet-session-end: the SessionEnd hook that keeps what the fleet writes down
# current. It returns at once and hands two commands to a detached worker:
#
#   fleet export                   findings, run records and quota history, as plain files in the hive
#   claude-hive --sessions-only    the stamped session archives, Claude's history and task lists
#
# WHY HERE AND NOT IN A LAUNCHD AGENT. Both read the hive, a Google Drive
# folder, and a launchd agent can stat it but not list it or read a file another
# process wrote (measured 2026-11-30: 823 PermissionError lines in one 04:00
# run, 22,943 `open: Operation not permitted` lines in claude-hive.launchd.log).
# An interactive session inherits its terminal's grant, so the end of a session
# is the one recurring moment these two can run where they work. Both refuse
# with a distinct status and one quiet line where they cannot list the hive
# (exit 3), so a session that has no grant costs a log line and nothing else.
# See hosts/common/home/fleet.nix.
#
# NEVER BLOCKS EXIT. The hook detaches in a new session (perl setsid, as
# switch-drive-jobs does; nohup where perl is missing), with stdin, stdout and
# stderr closed, and exits 0 whatever happens. The worker gives each command a
# bound of its own (FLEET_SESSION_END_BOUND for fleet export, default 120 s;
# FLEET_SESSION_END_HIVE_BOUND for claude-hive, default 300 s: the flag is
# seconds of work, the bound is for a wedged mount) through run_bounded, which
# kills the whole process group. Neither command is single-flight here because
# each is its own: `fleet export` skips quietly when its lock is held and
# claude-hive takes its own, so eight sessions closing together cost eight cheap
# refusals and one export. claude-hive --sessions-only takes a lock of ITS OWN
# (claude-hive-sessions.lock), not the full run's: it makes no links, and under
# the shared lock a session end that won it for up to 300 s made a switch's
# claude-hive job print "skipping this one" and be logged ok without having run.
#
# A session started by a script for a throwaway call (the archive titler,
# mcp-auth-warm) sets CLAUDE_ARCHIVE_SKIP, and is skipped here for the reason
# archive-conversation skips it: it would otherwise export once per nested call.
#
# Valid under /bin/bash 3.2: this runs from Claude Code's own PATH.

if [ "${1:-}" != "--worker" ]; then
  [ -n "${CLAUDE_ARCHIVE_SKIP:-}" ] && exit 0
  # Drain the hook payload so the writer never meets a closed pipe; the
  # session's own transcript is archive-conversation's business, not this.
  [ -t 0 ] || cat >/dev/null 2>&1 || true
  self="$(readlink -f "${BASH_SOURCE[0]}" 2>/dev/null || echo "${BASH_SOURCE[0]}")"
  if [ -x /usr/bin/perl ]; then
    /usr/bin/perl -MPOSIX -e 'POSIX::setsid(); exec {$ARGV[0]} @ARGV or exit 127' \
      /bin/bash "$self" --worker </dev/null >/dev/null 2>&1 &
  else
    nohup /bin/bash "$self" --worker </dev/null >/dev/null 2>&1 &
  fi
  exit 0
fi

# ── Worker ───────────────────────────────────────────────────────────────────
here="$(dirname "$(readlink -f "${BASH_SOURCE[0]}" 2>/dev/null || echo "${BASH_SOURCE[0]}")")"
_libdir="$here/lib"
[ -d "$_libdir" ] || { _sc_r="${SC_SYSTEM_REPO:-}"
  [ -n "$_sc_r" ] || _sc_r="$(sed -n "s/^SC_SYSTEM_REPO='\(.*\)'$/\1/p" "${SC_PATHS_ENV:-/etc/system-config/paths.env}" 2>/dev/null | head -n 1 || true)"
  _libdir="$_sc_r/scripts/lib"; }
[ -d "$_libdir" ] || { echo "$(basename "$0"): cannot find scripts/lib (set SC_SYSTEM_REPO or run it from the checkout)" >&2; exit 1; }
# shellcheck source=lib/proc.sh
. "$_libdir/proc.sh" 2>/dev/null || exit 0
# shellcheck source=lib/log.sh
. "$_libdir/log.sh" 2>/dev/null || exit 0
unset _libdir

# shellcheck disable=SC2034  # read by log_quiet in lib/log.sh
LOG="${FLEET_SESSION_END_LOG:-$HOME/.cache/system-config/fleet-session-end.log}"
log_quiet "session end: start"

# The deployed names first (home-manager's links), then the checkout's scripts
# beside this one: a store copy and a checkout both work.
bin="$HOME/.local/bin"
pick() {   # pick <deployed name> <sibling script>: the first that is executable
  if [ -x "$bin/$1" ]; then printf '%s' "$bin/$1"
  elif [ -f "$here/$2" ]; then printf '%s' "$here/$2"
  fi
}

fleet_bin="${FLEET_BIN:-$(pick fleet fleet.py)}"
hive_bin="$(pick claude-hive claude-hive.sh)"

run() {   # run <label> <bound> <cmd...>
  local label="$1" bound="$2" rc=0
  shift 2
  run_bounded "$bound" "$@" || rc=$?
  case "$rc" in
    0)   log_quiet "$label: ok" ;;
    3)   log_quiet "$label: the hive cannot be listed from here (exit 3); nothing written" ;;
    124) log_quiet "$label: still running after ${bound} s, killed" ;;
    *)   log_quiet "$label: exit $rc" ;;
  esac
}

if [ -n "$fleet_bin" ]; then
  case "$fleet_bin" in
    *.py) run "fleet export" "${FLEET_SESSION_END_BOUND:-120}" python3 "$fleet_bin" export ;;
    *)    run "fleet export" "${FLEET_SESSION_END_BOUND:-120}" "$fleet_bin" export ;;
  esac
else
  log_quiet "fleet export: no fleet command found"
fi
if [ -n "$hive_bin" ]; then
  case "$hive_bin" in
    *.sh) run "claude-hive --sessions-only" "${FLEET_SESSION_END_HIVE_BOUND:-300}" bash "$hive_bin" --sessions-only ;;
    *)    run "claude-hive --sessions-only" "${FLEET_SESSION_END_HIVE_BOUND:-300}" "$hive_bin" --sessions-only ;;
  esac
else
  log_quiet "claude-hive --sessions-only: no claude-hive found"
fi
log_quiet "session end: done"
exit 0
