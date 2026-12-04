#!/usr/bin/env bash
# Daily Nix store maintenance: retain the two most recently numbered system
# generations, then collect and hardlink-dedupe what survives.
# what survives. Wired as a launchd SYSTEM DAEMON (root) in
# hosts/common/nix-gc.nix.
#
# It MUST run as root. The darwin system profile
# (/nix/var/nix/profiles/system-*-link) is root-owned, so a user-level
# `nix-collect-garbage` silently skips it and old system generations accumulate
# forever — each obsolete nixpkgs revision pinning its own ~11 GB closure. This
# ran as a home-manager user agent originally and had never collected a single
# system generation.
#
# Safe to run while a direnv-loaded shell is active: it retains two system
# profile generations, and every live devShell is pinned by its own auto
# gcroot, which the GC honours regardless of owner.
#
# Where it writes depends on who runs it, and root writes nothing the user can
# redirect (2026-10-07 review: the daemon runs with the user's HOME at a time
# the user knows, and a root append through a name under ~/.cache that the
# user swapped for a symlink could append to a file in /etc/sudoers.d). As
# root -- the daemon, or `sudo nix-housekeeping` -- its log is
# /Library/Logs/system-config/nix-housekeeping.log and its optimise stamp is
# under /var/db/system-config, both root:wheel directories activation makes;
# run by the user it keeps its own log and stamp in ~/.cache/system-config.
# Either way each directory must be one only the running uid can write
# (lib/nix-gc.sh owned_dir), and the one thing it makes under the user's home
# is the shared maintenance-lock symlink. Logs rotate at 5 MB.

set -uo pipefail

# The libraries come from the same store path as this script, never from a
# checkout: as root, a tree the user can write must not be sourced.
_LIBDIR="$(dirname "$(readlink -f "${BASH_SOURCE[0]}" 2>/dev/null || echo "${BASH_SOURCE[0]}")")/lib"
for _lib in log.sh proc.sh nix-gc.sh; do
  [ -r "$_LIBDIR/$_lib" ] || { echo "nix-housekeeping: missing $_LIBDIR/$_lib" >&2; exit 1; }
  # shellcheck disable=SC1090
  . "$_LIBDIR/$_lib"
done
unset _LIBDIR _lib

if [ "$(id -u)" -eq 0 ]; then
  LOG_DIR="${NIX_HOUSEKEEPING_LOG_DIR:-/Library/Logs/system-config}"
  STATE_DIR="${NIX_HOUSEKEEPING_STATE_DIR:-/var/db/system-config}"
else
  LOG_DIR="${NIX_HOUSEKEEPING_LOG_DIR:-$HOME/.cache/system-config}"
  STATE_DIR="${NIX_HOUSEKEEPING_STATE_DIR:-$HOME/.cache/system-config}"
fi
LOG="${LOG_DIR}/nix-housekeeping.log"
OPTIMISE_STAMP="${STATE_DIR}/store-optimise.stamp"
LOCK_DIR="${HOME:?nix-housekeeping: HOME must name the user whose cache holds the maintenance lock}/.cache/system-config"
HOUSEKEEPING_LOCK="${LOCK_DIR}/nix-maintenance.lock"

if ! owned_dir "$LOG_DIR" 0755 || ! owned_dir "$STATE_DIR" 0700; then
  echo "nix-housekeeping: $LOG_DIR or $STATE_DIR is not a directory only uid $(id -u) can write; not running" >&2
  exit 1
fi
for f in "$LOG" "$OPTIMISE_STAMP"; do
  if [ -L "$f" ]; then echo "nix-housekeeping: $f is a symlink; refusing to write through it" >&2; exit 1; fi
done
log_init "$LOG"

exec >>"$LOG" 2>&1

# A missed launchd wake can deliver more than one calendar tick.  GC is safe
# against Nix's own database locks, but two full closure walks compete for disk
# and make a switch needlessly slower, so only one housekeeping pass may run.
if ! real_dir "$LOCK_DIR"; then
  echo "nix-housekeeping: $LOCK_DIR is missing or reached through a symlink; not taking the maintenance lock there, skipping"
  exit 1
fi
single_flight_lock "$HOUSEKEEPING_LOCK"; lock_rc=$?
if [ "$lock_rc" -eq 1 ]; then
  echo "nix-housekeeping: another run holds the lock (pid ${SFL_PID:-?}); skipping"
  exit 0
elif [ "$lock_rc" -ne 0 ]; then
  echo "nix-housekeeping: could not take $HOUSEKEEPING_LOCK; skipping"
  exit 1
fi
trap 'single_flight_release "$HOUSEKEEPING_LOCK"' EXIT

# Determinate puts the daemon profile here. The user-profile fallback is for a
# user run only: as root, $HOME is the user's and so is anything under it.
NIX_BIN="${NIX_HOUSEKEEPING_NIX_BIN:-/nix/var/nix/profiles/default/bin}"
if [ ! -x "$NIX_BIN/nix" ] && [ "$(id -u)" -ne 0 ]; then NIX_BIN="${HOME}/.nix-profile/bin"; fi
export PATH="$NIX_BIN:$PATH"

echo "── $(date '+%Y-%m-%d %H:%M:%S') ────────────────────────────────────────────"

# Store size via df, NOT `du -sh /nix/store`. The Determinate installer puts the
# store on its own APFS volume, so df reads the figure out of the filesystem
# header instantly; du walked ~1M inodes to print the same number, twice per
# run, and that walk cost more I/O than the GC it was measuring. If /nix is
# somehow not its own mount, report unknown rather than fall back to the walk.
store_used() {
  # One df: the "Mounted on" guard and the "Used" column come out of the same
  # row, so a second -k invocation just to read $NF is pure duplication.
  /bin/df -h /nix 2>/dev/null | awk 'NR==2 && $NF == "/nix" {print $3}'
}

before=$(store_used)
echo "store size before: ${before:-unknown}"

# Retain the two most recently numbered generations of every profile: the
# darwin system profile, and since 2026-09-23 the other profiles too, because
# system-only pruning left old user/default profiles rooting entire closures
# for ever. The former age-based sweep could leave a Mac with no rollback
# after three quiet days; `+2` is explicit retention, then the plain collector
# only reclaims paths no retained generation or live gcroot references.
#
# WHO RUNS nix-env, per directory (2026-10-07 review). nix-env opens
# <profile>.lock FOLLOWING symlinks, and rewrites the generation links beside
# it: measured on Nix 2.35.2 with the lock a symlink, a missing target is
# CREATED (0600, "d" written into it) and a non-empty one makes nix-env spin
# at 99% CPU for ever. Run as root on a profile in a directory the user can
# write, `profile.lock -> /etc/sudoers.d/zz` breaks sudo, `-> /etc/nologin`
# blocks ssh and mosh, and any non-empty root file wedges this job while it
# holds the maintenance lock. So:
#   - profiles under the system root are pruned in this process only when
#     their directory passes safe_dir (a real directory this uid owns that no
#     one else can write); any other, a user-owned per-user/<name> included,
#     is skipped and logged;
#   - the user's own profiles ($HOME/.local/state/nix/profiles) are pruned AS
#     THAT USER, with the same nix-env binary, through sudo -u (no password
#     from root), so whatever they planted there acts with their own rights.
# Generation-link names (<profile>-<n>-link) are what mark a profile.
SYSTEM_PROFILES="${NIX_HOUSEKEEPING_SYSTEM_PROFILES:-/nix/var/nix/profiles}"
USER_PROFILES="$HOME/.local/state/nix/profiles"
HOME_UID="${NIX_HOUSEKEEPING_HOME_UID:-$(/usr/bin/stat -f %u "$HOME" 2>/dev/null)}"
SUDO="${NIX_HOUSEKEEPING_SUDO:-/usr/bin/sudo}"
NIX_ENV="$NIX_BIN/nix-env"
[ -x "$NIX_ENV" ] || NIX_ENV="$(command -v nix-env)"

list_profiles() {   # <root>: the profiles under <root>, one per line
  [ -d "$1" ] && [ ! -L "$1" ] || return 0
  /usr/bin/find "$1" -maxdepth 3 -type l -name '*-link' -print 2>/dev/null |
    /usr/bin/sed -nE 's/-[0-9]+-link$//p' | /usr/bin/sort -u
}

while IFS= read -r profile; do
  [ -L "$profile" ] || continue
  if ! safe_dir "$(dirname "$profile")"; then
    echo "── skipping $profile: its directory is not one only uid $(id -u) can write"
    continue
  fi
  echo "── retaining two generations: $profile"
  "$NIX_ENV" --profile "$profile" --delete-generations +2 \
    || echo "  (generation pruning returned non-zero, continuing)"
done < <(list_profiles "$SYSTEM_PROFILES")

case "$HOME_UID" in
  ''|*[!0-9]*) echo "── skipping $USER_PROFILES: cannot tell who owns $HOME" ;;
  *)
    while IFS= read -r profile; do
      [ -L "$profile" ] || continue
      echo "── retaining two generations (as uid $HOME_UID): $profile"
      if [ "$HOME_UID" = "$(id -u)" ]; then
        "$NIX_ENV" --profile "$profile" --delete-generations +2
      else
        "$SUDO" -n -H -u "#$HOME_UID" "$NIX_ENV" --profile "$profile" --delete-generations +2
      fi || echo "  (generation pruning returned non-zero, continuing)"
    done < <(list_profiles "$USER_PROFILES")
    ;;
esac
echo "── nix-collect-garbage"
nix-collect-garbage || echo "  (gc returned non-zero, continuing)"

# `nix store optimise` re-hashes the whole surviving store to hardlink
# duplicates — the single most expensive thing this script does. GC runs daily
# because generations are what pin disk; dedupe does not need that cadence (it
# only ever has a few days of new paths to fold in), so it is
# stamped down to at most weekly. Skipping a run costs nothing but a few days
# of un-deduped paths, which the next run picks up.
optimise_age=$(stamp_age "$OPTIMISE_STAMP")
if [ "$optimise_age" -ge 604800 ]; then   # 7 days — weekly at most
  echo "── nix store optimise"
  if nix store optimise; then
    touch "$OPTIMISE_STAMP"
  else
    echo "  (optimise returned non-zero, continuing)"
  fi
else
  echo "── nix store optimise: skipped (ran $(( optimise_age / 86400 ))d ago, weekly cadence)"
fi

after=$(store_used)
echo "store size after:  ${after:-unknown}"
echo "done."
