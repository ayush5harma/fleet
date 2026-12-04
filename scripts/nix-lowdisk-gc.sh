#!/usr/bin/env bash
# Low-disk store collection. A ROOT launchd daemon (hosts/common/nix-gc.nix)
# runs this every few minutes; when /nix has less than the floor free
# (lib/nix-gc.sh, 10 GiB), it collects unreachable store paths until the
# target (25 GiB) is free and logs what it freed to
# /Library/Logs/system-config/nix-lowdisk-gc.log. Above the floor it does
# nothing and writes nothing.
#
# This replaces the daemon's synchronous auto-GC (min-free), which is off
# since 2026-10-07 because it deadlocked clients: a client uploading a tarball
# (RemoteStore::addToStore) waited on a daemon worker sitting in
# LocalStore::autoGC(sync), whose GC thread was writing its "deleting" lines
# to that same client -- which was not reading. This collection cannot do
# that: it is a client of its own (`nix-store --gc`), its log stream goes to
# its own connection and into a file, never to a client that is busy writing.
# No other client waits on it either, because with min-free = 0 no daemon
# worker calls autoGC at all.
#
# Unreachable paths only: retiring generations stays nix-housekeeping's daily
# job. It takes the maintenance lock that nix-switch and nix-housekeeping
# share, so it never runs beside a switch -- a collection mid-switch would
# delete freshly fetched, not yet rooted inputs and the build would fetch them
# again. The collection is bounded, so a stalled one cannot hold that lock
# (and so refuse every switch) for ever, and a cooldown stops a pass that
# freed little from walking the whole store every few minutes.
#
# ROOT WRITES NOTHING THE USER CAN REDIRECT (2026-10-07 review). The user can
# fill the disk on purpose and so choose when this runs, and anything root
# writes or chowns under ~/.cache can be swapped for a symlink in that window.
# So the stamp, the GC output and the log live in root-owned directories
# (STATE_DIR, LOG_DIR) that are checked to be ours and not writable by anyone
# else, which also makes the symlink checks on the files race-free. The one
# thing written under the user's cache is the shared lock, a symlink created
# and removed with symlink(2) and unlink, neither of which follows a link; its
# directory must resolve to itself, so a symlinked cache is refused.
set -uo pipefail
umask 022

# No fallback to a checkout: as root, the libraries must come from the same
# store path as this script, never from a tree the user can write.
_LIBDIR="$(dirname "$(readlink -f "${BASH_SOURCE[0]}" 2>/dev/null || echo "${BASH_SOURCE[0]}")")/lib"
for _lib in log.sh proc.sh nix-gc.sh; do
  [ -r "$_LIBDIR/$_lib" ] || { echo "nix-lowdisk-gc: missing $_LIBDIR/$_lib" >&2; exit 1; }
  # shellcheck disable=SC1090
  . "$_LIBDIR/$_lib"
done
unset _LIBDIR _lib

LOG_DIR="${NIX_LOWDISK_LOG_DIR:-/Library/Logs/system-config}"
STATE_DIR="${NIX_LOWDISK_STATE_DIR:-/var/db/system-config}"
LOG="${LOG_DIR}/nix-lowdisk-gc.log"
STAMP="${STATE_DIR}/nix-lowdisk-gc.stamp"
LOCK_DIR="${HOME:?nix-lowdisk-gc: HOME must name the user whose cache holds the maintenance lock}/.cache/system-config"
LOCK="${LOCK_DIR}/nix-maintenance.lock"

# Seconds, each overridable for tests and a one-off run. 30 minutes after a
# pass that freed real space: refilling 15 GiB in half an hour is not this
# Mac's workload. 6 hours after one that freed under 1 GiB (everything still
# rooted, or the pass was killed): walking a store with no garbage 48 times a
# day costs I/O and frees nothing. 30 minutes bounds the collection itself.
num_or() { case "$1" in ''|*[!0-9]*) printf '%s\n' "$2" ;; *) printf '%s\n' "$1" ;; esac; }
COOLDOWN_SECS="$(num_or "${NIX_LOWDISK_COOLDOWN_SECS:-}" 1800)"
IDLE_COOLDOWN_SECS="$(num_or "${NIX_LOWDISK_IDLE_COOLDOWN_SECS:-}" 21600)"
MIN_USEFUL_BYTES="$(num_or "${NIX_LOWDISK_MIN_USEFUL_BYTES:-}" 1073741824)"
GC_TIMEOUT_SECS="$(num_or "${NIX_LOWDISK_GC_TIMEOUT_SECS:-}" 1800)"
NIX_STORE="${NIX_LOWDISK_NIX_STORE:-/nix/var/nix/profiles/default/bin/nix-store}"

err() { echo "nix-lowdisk-gc: $(date '+%Y-%m-%d %H:%M:%S') $*" >&2; }

free="$(nix_store_free_bytes)"
if [ -z "$free" ]; then
  # Stderr is the launchd sidecar: loud enough to find, and no collection on a guess.
  err "df gave no usable free-space figure for /nix/store; not collecting"
  exit 1
fi
want="$(nix_gc_want "$free")" || exit 0

if ! owned_dir "$STATE_DIR" 0700 || ! owned_dir "$LOG_DIR" 0755; then
  err "$STATE_DIR or $LOG_DIR is not a directory only uid $(id -u) can write; not collecting"
  exit 1
fi
for f in "$LOG" "$STAMP"; do
  if [ -L "$f" ]; then err "$f is a symlink; refusing to write through it"; exit 1; fi
done

# The stamp's mtime is when the last pass ended (or started, if it died); its
# content is how long to wait after that.
cooldown="$(num_or "$(head -n 1 "$STAMP" 2>/dev/null)" "$COOLDOWN_SECS")"
[ "$(stamp_age "$STAMP")" -ge "$cooldown" ] || exit 0

log_init "$LOG"
if ! real_dir "$LOCK_DIR"; then
  log "low-disk: $LOCK_DIR is missing or reached through a symlink; not taking the maintenance lock there, not collecting"
  exit 1
fi
single_flight_lock "$LOCK"; lock_rc=$?
if [ "$lock_rc" -eq 1 ]; then
  log "low-disk: $(human_bytes "$free") free on /nix, under the $(human_bytes "$NIX_GC_FLOOR_BYTES") floor; maintenance holds the lock (pid ${SFL_PID:-?}), retrying at the next check"
  exit 0
elif [ "$lock_rc" -ne 0 ]; then
  log "low-disk: could not take $LOCK; not collecting"
  exit 1
fi

# From here this run owns the lock, the GC output file and, while it runs,
# the collection's process group; the EXIT trap gives back exactly those, and
# a signal is turned into an exit so the trap runs then too.
GC_OUT=""
cleanup() {
  # The group, then the pid: a signal landing between the fork and perl's
  # setpgrp finds no group yet (bounded_capture's timeout path does the same).
  if [ -n "${BOUNDED_PID:-}" ]; then
    kill -9 -- "-$BOUNDED_PID" 2>/dev/null || true
    kill -9 "$BOUNDED_PID" 2>/dev/null || true
  fi
  [ -z "$GC_OUT" ] || rm -f "$GC_OUT"
  single_flight_release "$LOCK"
}
trap cleanup EXIT
trap 'exit 143' TERM
trap 'exit 130' INT
trap 'exit 129' HUP

# Stamped before the collection with the short cooldown, so a pass that dies
# midway still waits rather than restarting on the next tick.
printf '%s\n' "$COOLDOWN_SECS" >"$STAMP"
GC_OUT="$(mktemp "$STATE_DIR/gc-output.XXXXXX")" || { log "low-disk: mktemp in $STATE_DIR failed; not collecting"; exit 1; }
log "low-disk: $(human_bytes "$free") free on /nix, under the $(human_bytes "$NIX_GC_FLOOR_BYTES") floor; collecting up to $(human_bytes "$want")"
bounded_capture "$GC_TIMEOUT_SECS" 1 "$GC_OUT" "$NIX_STORE" --gc --max-freed "$want"
rc=$?
# One "deleting '...'" line per path is thousands of lines; the count and
# nix-store's own closing "N store paths deleted, X freed" line are the record.
awk 'index($0, "deleting '\''/nix/store/") == 1 { n++; next } { print "  " $0 }
     END { printf "  (%d store paths deleted)\n", n }' "$GC_OUT" >>"$LOG"
[ "$rc" -ne 124 ] || log "low-disk: nix-store --gc was still running after ${GC_TIMEOUT_SECS}s and was killed"

after="$(nix_store_free_bytes)"
freed=$(( ${after:-0} - free ))
next="$COOLDOWN_SECS"
[ "$freed" -ge "$MIN_USEFUL_BYTES" ] || next="$IDLE_COOLDOWN_SECS"
printf '%s\n' "$next" >"$STAMP"
log "low-disk: nix-store --gc exited $rc; $(human_bytes "${after:-0}") free on /nix now; next pass no sooner than ${next}s"
exit "$rc"
