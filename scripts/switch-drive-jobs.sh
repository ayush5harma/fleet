#!/usr/bin/env bash
# switch-drive-jobs: the Drive-bound tail of a switch, run AFTER activation
# returns instead of inside it (2026-10-07).
#
#   switch-drive-jobs [--detach] [--dry-run] [--drive-root <dir>]
#                     [--filing-root <dir>]... [--extra-path <dir>] <job>...
#
#   jobs, always run in THIS order whatever order they are given in:
#     --hive               claude-hive.sh                         (bound  600 s)
#     --filing             filing-system.sh --apply --quiet       (bound  120 s
#                          --root <dir>, once per --filing-root    per root)
#     --hive-backup        resilience-backup.sh --hive-only       (bound  600 s)
#     --fleet-durable      fleet export, then fleet doctor        (bound  300 s)
#     --messages           messages-backup.sh --switch            (bound  600 s)
#     --archive-backfill   archive-conversation.sh --backfill     (bound 1200 s)
#     --artifacts          artifacts-reconcile.sh --apply         (bound  600 s)
#     --sidecars           html-sidecars.sh --apply --quiet       (bound  120 s)
#                          --root <the --drive-root dir>
#
# WHY. Measured on the work Mac on 2026-10-07: the user half of activation
# spent 430 s in claudeHive (rsync into the Google Drive FileProvider mount)
# and 458 s in archiveBackfill (titling and writing past sessions into
# Drive), 59 s in filingSystem and 13 s in artifactsReconcile -- all of it
# after the closure was built,
# with the switch, its terminal and its maintenance lock held for the whole
# of it. None of that output is something a session needs at its start:
# what a session needs is the ~/.claude links into the hive, and the switch
# still makes those synchronously the first time (claude.nix's claudeHive
# entry runs claude-hive.sh itself whenever the links are not yet in place).
# Everything else -- adopting a new project's memory directory, the
# skills-export copy, the folder-system reconcile, the hive tar, the Messages copy, the transcript
# backfill, the artifacts flattening and the viewer-link sidecars -- is a
# copy INTO Drive that is just as correct a few minutes later.
#
# Which jobs a host runs is declared at evaluation time: each owner adds its
# flag to the home-manager list option `sc.driveJobs` under its own gate
# (--archive-backfill only on a "full" host, which
# test/archive-backfill/activation-gate.sh asserts), and one activation entry
# (driveJobs, hosts/common/home/activation.nix) hands the list to this script
# with --detach. The order is this script's, below, not the list's.
#
# WHY NOT launchd. Only claude-hive has an agent, and the rest cannot have
# one: reading the Drive mount and ~/Library/Messages is TCC-gated, and a
# launchd agent has no responsible app to inherit a grant from (the reason
# resilienceHive and messagesBackup moved into the switch on 2026-09-20). A process forked from the switch keeps the
# terminal app as its responsible process even after setsid and after its
# parent exits -- measured 2026-10-07: a child detached exactly as --detach
# does it, reparented to launchd (PPID 1) in its own session, read the first
# bytes of ~/Library/Messages/chat.db after the parent had exited.
#
# ORDER keeps every constraint the activation's DAG had: the folder system
# before the sidecars (whose moves they should see); the hive tar after
# claude-hive so it
# snapshots this switch's hive; Messages after the tar so two cold walks of a
# FileProvider mount never overlap; the sidecars after the artifacts
# reconcile, which owns the artifacts folder's own sidecars. claude-hive is
# also run by its launchd agent, whose RunAtLoad fires when the switch
# reloads a changed plist, so before AND after the hive job this waits for
# claude-hive's own single-flight lock to be free: a tar of the hive while
# the agent's rsync writes into it would be a snapshot of a moving tree.
#
# SAFETY. One run at a time (a single-flight lock); a run that finds another
# in flight WAITS for it (up to 30 min) rather than skipping, so the newest
# switch's scripts always get their turn. Every job keeps the bound and the
# "never fails anything" contract its activation entry had, and every job is
# itself idempotent and single-flight against its own other callers. Output
# goes to ~/.cache/system-config/switch-drive-jobs.log (rotated at 5 MB);
# each job's own log is unchanged. A summary of the last run is kept in
# ~/.local/state/system-config/switch-drive-jobs/last-run, and the NEXT
# switch prints one line when that run had a failure, so a background
# failure is never silent for longer than one switch.
set -uo pipefail

SELF="$(readlink -f "${BASH_SOURCE[0]}" 2>/dev/null || echo "${BASH_SOURCE[0]}")"
SCRIPTS="${SDJ_SCRIPTS_DIR:-$(dirname "$SELF")}"
_LIBDIR="$(dirname "$SELF")/lib"
[ -d "$_LIBDIR" ] || { _sc_r="${SC_SYSTEM_REPO:-}"
  [ -n "$_sc_r" ] || _sc_r="$(sed -n "s/^SC_SYSTEM_REPO='\(.*\)'$/\1/p" "${SC_PATHS_ENV:-/etc/system-config/paths.env}" 2>/dev/null | head -n 1 || true)"
  _LIBDIR="$_sc_r/scripts/lib"; }
[ -d "$_LIBDIR" ] || { echo "$(basename "$0"): cannot find scripts/lib (set SC_SYSTEM_REPO or run it from the checkout)" >&2; exit 1; }
# shellcheck source=lib/proc.sh
. "$_LIBDIR/proc.sh"
# shellcheck source=lib/log.sh
. "$_LIBDIR/log.sh"
unset _LIBDIR

LOG="$HOME/.cache/system-config/switch-drive-jobs.log"
STATE="$HOME/.local/state/system-config/switch-drive-jobs"
LOCK="$HOME/.cache/system-config/switch-drive-jobs.lock"
HIVE_LOCK="$HOME/.cache/system-config/claude-hive.lock"
# Tests shorten every bound and wait through these; nothing else sets them.
BOUND_OVERRIDE="${SDJ_BOUND:-}"
# A run that finds another in flight waits this long for it: the worst case
# of every bound below added up (two 600 s waits on claude-hive's lock, the
# hive 600, two filing roots at 120, hive tar 600, fleet 300, Messages 600,
# sessions restore 1800 and pack 1200, backfill 1200, artifacts 600, sidecars
# 120 = 8460 s), rounded up.
WAIT_MAX="${SDJ_WAIT_MAX:-8700}"
POLL="${SDJ_POLL:-5}"

DETACH=0 DRY=0 ROOT="" EXTRA=""
FILING_ROOTS=()
want_filing=0 want_hive=0 want_hive_backup=0 want_fleet=0 want_messages=0 want_backfill=0 want_artifacts=0 want_sidecars=0
ARGS=("$@")
while [ $# -gt 0 ]; do
  case "$1" in
    --detach)           DETACH=1 ;;
    --dry-run)          DRY=1 ;;
    --drive-root)       [ $# -ge 2 ] && [ "${2#--}" = "$2" ] || { echo "switch-drive-jobs: --drive-root needs a value" >&2; exit 2; }; ROOT="$2"; shift ;;
    --extra-path)       [ $# -ge 2 ] && [ "${2#--}" = "$2" ] || { echo "switch-drive-jobs: --extra-path needs a value" >&2; exit 2; }; EXTRA="$2"; shift ;;
    --filing-root)      [ $# -ge 2 ] && [ "${2#--}" = "$2" ] || { echo "switch-drive-jobs: --filing-root needs a value" >&2; exit 2; }; FILING_ROOTS+=("$2"); shift ;;
    --filing)           want_filing=1 ;;
    --hive)             want_hive=1 ;;
    --hive-backup)      want_hive_backup=1 ;;
    --fleet-durable)    want_fleet=1 ;;
    --messages)         want_messages=1 ;;
    --archive-backfill) want_backfill=1 ;;
    --artifacts)        want_artifacts=1 ;;
    --sidecars)         want_sidecars=1 ;;
    -h|--help)          sed -n '2,18p' "$SELF"; exit 0 ;;
    *) echo "switch-drive-jobs: unknown argument: $1" >&2; exit 2 ;;
  esac
  shift
done

# The names of the queued jobs, in run order, for the one-line announcement.
queued() {
  local q=""
  [ "$want_hive" -eq 1 ]        && q="$q claude-hive"
  [ "$want_filing" -eq 1 ]      && q="$q filing-system"
  [ "$want_hive_backup" -eq 1 ] && q="$q hive-backup"
  [ "$want_fleet" -eq 1 ]       && q="$q fleet-durable"
  [ "$want_messages" -eq 1 ]    && q="$q messages-backup"
  [ "$want_backfill" -eq 1 ]    && q="$q sessions-restore archive-backfill sessions-pack"
  [ "$want_artifacts" -eq 1 ]   && q="$q artifacts-reconcile"
  [ "$want_sidecars" -eq 1 ]    && q="$q html-sidecars"
  printf '%s' "${q# }"
}

# One line about the PREVIOUS background run, only when it needs attention.
# It starts with "WARNING:" and every failure summary carries "FAILED",
# because nix-switch's renderer hides indented lines that name neither
# unless --verbose (review of this branch, 2026-10-07).
report_previous() {
  local f="$STATE/last-run" line
  [ -s "$f" ] || return 0
  line="$(cat "$f" 2>/dev/null)"
  case "$line" in
    *FAILED*)
      echo "WARNING: the previous background Drive run needs a look: $line (log: ~/.cache/system-config/switch-drive-jobs.log)" ;;
  esac
}

if [ "$DETACH" -eq 1 ] && [ "$DRY" -eq 0 ]; then
  report_previous
  jobs_q="$(queued)"
  if [ -z "$jobs_q" ]; then exit 0; fi
  log_init "$LOG"
  # Re-run this script without --detach, in a NEW SESSION (setsid through
  # /usr/bin/perl, as lib/proc.sh's run_bounded uses it), stdin closed and
  # every byte of output in the log: nothing ties it to the switch's
  # terminal, pipe or process group, so neither nix-switch's renderer nor a
  # group kill aimed at the switch waits on it or reaches it.
  rest=()
  for a in "${ARGS[@]}"; do [ "$a" = "--detach" ] || rest+=("$a"); done
  if [ -x /usr/bin/perl ]; then
    /usr/bin/perl -MPOSIX -e 'POSIX::setsid(); exec {$ARGV[0]} @ARGV or exit 127' \
      /bin/bash "$SELF" "${rest[@]}" </dev/null >>"$LOG" 2>&1 &
  else
    nohup /bin/bash "$SELF" "${rest[@]}" </dev/null >>"$LOG" 2>&1 &
  fi
  # Unindented, so nix-switch's renderer shows it (dim) without --verbose.
  echo "switch-drive-jobs: continuing in the background (pid $!): $jobs_q -- log: ~/.cache/system-config/switch-drive-jobs.log"
  exit 0
fi

# Everything a job needs on PATH: the activation PATH it inherited, plus the
# system tools each entry used to append (codesign, curl, open, defaults)
# and, for html-sidecars, the age binary that decrypts the viewer URL.
PATH="$PATH:/usr/bin:/bin:/usr/sbin:/sbin${EXTRA:+:$EXTRA}"
export PATH

stamp() { /bin/date '+%Y-%m-%d %H:%M:%S'; }
say() { printf '%s %s\n' "$(stamp)" "$*"; }

# wait_free <lock> <secs>: return once <lock> is not held by a live pid, or
# 1 after <secs>. Uses the same owner/liveness reads as single_flight_lock.
wait_free() {
  local lock="$1" max="$2" n=0 p
  while :; do
    p="$(_sfl_owner "$lock")"
    { [ -z "$p" ] || ! _sfl_pid_alive "$p"; } && return 0
    [ "$n" -ge "$max" ] && return 1
    sleep "$POLL"; n=$((n + POLL))
  done
}

SUMMARY=""
note() { SUMMARY="${SUMMARY:+$SUMMARY, }$*"; }

# The job running right now, so a signal can take its whole process group
# down with this runner instead of leaving it orphaned outside any bound.
CUR_PID="" CUR_JOB=""

# bounded <secs> <cmd...>: run_bounded's process-group bound (lib/proc.sh),
# kept here rather than called because run_bounded keeps the child's pid to
# itself and the signal trap below needs it.
bounded() {
  local secs="$1" n=0 rc
  shift
  if [ -x /usr/bin/perl ]; then
    /usr/bin/perl -e 'setpgrp; exec {$ARGV[0]} @ARGV or exit 127' "$@" >/dev/null 2>&1 &
  else
    "$@" >/dev/null 2>&1 &
  fi
  CUR_PID=$!
  while kill -0 "$CUR_PID" 2>/dev/null; do
    if [ "$n" -ge "$secs" ]; then
      kill -9 -- "-$CUR_PID" 2>/dev/null || true
      kill -9 "$CUR_PID" 2>/dev/null || true
      wait "$CUR_PID" 2>/dev/null; CUR_PID=""; return 124
    fi
    sleep 1; n=$((n + 1))
  done
  wait "$CUR_PID"; rc=$?
  CUR_PID=""
  return "$rc"
}

# job <name> <bound> <cmd...>: run one job under its bound, its output into
# this log, and record how it ended.
job() {
  local name="$1" bound="$2" rc=0 t0 dt
  shift 2
  [ -n "$BOUND_OVERRIDE" ] && bound="$BOUND_OVERRIDE"
  t0="$(/bin/date +%s)"
  CUR_JOB="$name"
  say "--> $name"
  bounded "$bound" /bin/bash -c 'exec "$@" >>"$0" 2>&1' "$LOG" "$@" || rc=$?
  CUR_JOB=""
  dt=$(( $(/bin/date +%s) - t0 ))
  case "$rc" in
    0)   say "<-- $name ok (${dt} s)"; note "$name ok" ;;
    124) say "<-- $name FAILED: still running after ${bound} s -- killed; its next run resumes"; note "$name FAILED (still running after ${bound} s, killed)" ;;
    *)   say "<-- $name FAILED (exit $rc, ${dt} s)"; note "$name FAILED (exit $rc)" ;;
  esac
}

# dry <cmd...>: a job's own preview, bounded like the real thing would be
# (120 s) so a wedged mount cannot hang a dry-run switch, its output shown.
dry() {
  local out rc=0
  out="$(mktemp "${TMPDIR:-/tmp}/switch-drive-jobs-dry.XXXXXX")" || return 0
  bounded_capture 120 1 "$out" "$@" || rc=$?
  cat "$out"; rm -f "$out"
  [ "$rc" -eq 124 ] && echo "WARNING: dry run of $* still running after 120 s -- stopped"
  return 0
}

if [ "$DRY" -eq 1 ]; then
  # A preview runs each job's OWN dry mode where it has one, in the
  # foreground, and names the rest. Nothing is locked, written or detached.
  [ "$want_hive" -eq 1 ]        && dry bash "$SCRIPTS/claude-hive.sh" --dry-run
  if [ "$want_filing" -eq 1 ]; then
    for r in ${FILING_ROOTS[@]+"${FILING_ROOTS[@]}"}; do dry bash "$SCRIPTS/filing-system.sh" --quiet --root "$r"; done
  fi
  [ "$want_hive_backup" -eq 1 ] && echo "would run (background): resilience-backup --hive-only"
  [ "$want_fleet" -eq 1 ]       && echo "would run (background): fleet export; fleet doctor"
  [ "$want_messages" -eq 1 ]    && echo "would run (background): messages-backup --switch"
  [ "$want_backfill" -eq 1 ]    && dry bash "$SCRIPTS/archive-conversation.sh" --backfill --dry-run
  [ "$want_backfill" -eq 1 ]    && echo "would run (background): claude-sessions --restore --auto; claude-sessions --pack"
  [ "$want_artifacts" -eq 1 ]   && dry bash "$SCRIPTS/artifacts-reconcile.sh"
  if [ "$want_sidecars" -eq 1 ] && [ -n "$ROOT" ]; then
    dry bash "$SCRIPTS/html-sidecars.sh" --root "$ROOT"
  fi
  exit 0
fi

log_init "$LOG"
mkdir -p "$STATE" 2>/dev/null
_note_lock() { say "switch-drive-jobs: $*"; }
# Wait for a run in flight, and keep waiting if another waiter wins the
# race for the lock when it frees: only the overall deadline, or a lock
# that cannot be taken at all, gives up.
t_wait0="$(/bin/date +%s)"
while :; do
  single_flight_lock "$LOCK" _note_lock; lrc=$?
  [ "$lrc" -eq 1 ] || break
  left=$(( WAIT_MAX - ($(/bin/date +%s) - t_wait0) ))
  [ "$left" -gt 0 ] || break
  say "another run (pid ${SFL_PID:-?}) is in flight -- waiting for it (up to ${left} s more)"
  wait_free "$LOCK" "$left" || true
done
if [ "$lrc" -ne 0 ]; then
  say "could not take the lock (rc $lrc) -- this run's jobs are left to the next switch: $(queued)"
  printf '%s %s\n' "$(stamp)" "skipped, lock held: $(queued) FAILED" >"$STATE/last-run"
  exit 0
fi
trap 'single_flight_release "$LOCK"' EXIT
# Until this run writes its summary, last-run says it is running, so a run
# killed outright (SIGKILL, power loss) is reported by the next switch rather
# than hidden behind the previous run's success.
printf '%s %s\n' "$(stamp)" "running: $(queued) FAILED if this persists" >"$STATE/last-run"
on_signal() {
  if [ -n "$CUR_PID" ]; then
    kill -TERM -- "-$CUR_PID" 2>/dev/null || kill -TERM "$CUR_PID" 2>/dev/null || true
    sleep 1
    kill -9 -- "-$CUR_PID" 2>/dev/null || true
  fi
  say "interrupted by SIG$1 during ${CUR_JOB:-the run} -- stopped it"
  printf '%s %s\n' "$(stamp)" "interrupted by SIG$1 during ${CUR_JOB:-the run} FAILED${SUMMARY:+ (before it: $SUMMARY)}" >"$STATE/last-run"
  exit 143
}
trap 'on_signal TERM' TERM
trap 'on_signal INT' INT
trap 'on_signal HUP' HUP

# The fleet's two durable-state commands, from the terminal that ran the switch
# (the one place a Mac is certain to hold the grant that lists the hive; a
# launchd agent cannot). `fleet export` writes findings, run records and quota
# history into the hive as plain files; `fleet doctor` then checks everything
# durable is where an erase would find it, and leaves the report `pending`
# reads. The job fails only when the EXPORT does: a doctor that finds gaps
# exits non-zero by design, names every one of them, and `pending` carries
# them, so a second warning here would say the same thing twice. Exit 3 from
# the export is "this process cannot list the hive" (Drive not signed in yet,
# a fresh Mac): quiet, and the doctor reports the check as unknown. The fleet
# is the wrapper home-manager links (it names its own Python), and the doctor
# runs even when the export failed so the report is current either way.
FLEET_DURABLE='f="$HOME/.local/bin/fleet"
[ -x "$f" ] || { echo "fleet-durable: $f is not installed" >&2; exit 1; }
"$f" export; ex=$?
"$f" doctor; dr=$?
[ "$dr" -eq 0 ] || echo "fleet-durable: fleet doctor found gaps (exit $dr); pending names them"
[ "$ex" -eq 3 ] && { echo "fleet-durable: the hive cannot be listed from here; nothing exported"; ex=0; }
exit "$ex"'
FLEET_DURABLE="${SDJ_FLEET_DURABLE:-$FLEET_DURABLE}"

say "start: $(queued)"
if [ "$want_hive" -eq 1 ]; then
  wait_free "$HIVE_LOCK" 600 || say "claude-hive's lock is still held after 600 s; running anyway (it will skip itself)"
  job claude-hive 600 bash "$SCRIPTS/claude-hive.sh"
  wait_free "$HIVE_LOCK" 600 || say "claude-hive's lock is still held after 600 s"
fi
if [ "$want_filing" -eq 1 ]; then
  for r in ${FILING_ROOTS[@]+"${FILING_ROOTS[@]}"}; do
    job "filing-system $(basename "$r")" 120 bash "$SCRIPTS/filing-system.sh" --apply --quiet --root "$r"
  done
fi
[ "$want_hive_backup" -eq 1 ] && job hive-backup         600  bash "$SCRIPTS/resilience-backup.sh" --hive-only
[ "$want_fleet" -eq 1 ]       && job fleet-durable       300  /bin/bash -c "$FLEET_DURABLE"
[ "$want_messages" -eq 1 ]    && job messages-backup     600  bash "$SCRIPTS/messages-backup.sh" --switch
# claude-sessions shares the backfill's flag because it shares its privacy gate
# (full transcripts, sc.claude.archiveMode). Restore goes FIRST: it enters what
# it brings back in the archive's ledger, so the backfill does not take a fresh
# Mac's whole history for new sessions. Pack goes last, on what is there then.
[ "$want_backfill" -eq 1 ]    && job sessions-restore    1800 bash "$SCRIPTS/claude-sessions.sh" --restore --auto
[ "$want_backfill" -eq 1 ]    && job archive-backfill    1200 bash "$SCRIPTS/archive-conversation.sh" --backfill --budget 300
[ "$want_backfill" -eq 1 ]    && job sessions-pack       1200 bash "$SCRIPTS/claude-sessions.sh" --pack
[ "$want_artifacts" -eq 1 ]   && job artifacts-reconcile 600  bash "$SCRIPTS/artifacts-reconcile.sh" --apply
if [ "$want_sidecars" -eq 1 ]; then
  if [ -n "$ROOT" ]; then
    job html-sidecars 120 bash "$SCRIPTS/html-sidecars.sh" --apply --quiet --root "$ROOT"
  else
    say "html-sidecars queued without --drive-root -- skipped"; note "html-sidecars FAILED (no --drive-root)"
  fi
fi
say "done: ${SUMMARY:-nothing ran}"
printf '%s %s\n' "$(stamp)" "${SUMMARY:-nothing ran}" >"$STATE/last-run"
exit 0
