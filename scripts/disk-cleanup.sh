#!/usr/bin/env bash
# Conservative reclamation for bytes this flake can recreate.  It deliberately
# never follows cloud paths or touches Downloads, projects, package-manager
# stores, IDE data, or user Trash: a local path is not evidence of a backup.
#
# Dry-run is the default.  The 11:00 launchd job passes --apply after a full
# dry-run has made its narrow allowlist inspectable.  Source work copies are
# retained for 21 days so normal input rebuilds remain incremental; installer
# transfer leftovers wait 3 days so a slow authenticated download is not cut
# off by a missed-wake run.

set -uo pipefail

MODE=dry-run
case "${1:-}" in
  "") ;;
  --dry-run) ;;
  --apply) MODE=apply ;;
  -h|--help)
    echo "Usage: disk-cleanup [--dry-run|--apply]"
    exit 0 ;;
  *) echo "disk-cleanup: unknown argument: $1" >&2; exit 2 ;;
esac

# The deployed binary is a store symlink.  Resolve it before locating lib/ so
# a launchd run uses the matching store revision rather than a mutable checkout.
SCRIPT_PATH="$(readlink -f "${BASH_SOURCE[0]}" 2>/dev/null || echo "${BASH_SOURCE[0]}")"
SCRIPT_DIR="$(cd "$(dirname "$SCRIPT_PATH")" && pwd)"
LIB_DIR="${DISK_CLEANUP_LIB_DIR:-$SCRIPT_DIR/lib}"
# shellcheck disable=SC1091
. "$LIB_DIR/log.sh" || exit 1
# shellcheck disable=SC1091
. "$LIB_DIR/proc.sh" || exit 1

# launchd starts with only macOS system paths.  The two vendor-maintained cache
# collectors below are Nix-installed user tools, so find the same profiles an
# interactive shell uses without depending on a mutable shell startup file.
cleanup_user=$(id -un)
export PATH="/run/current-system/sw/bin:/etc/profiles/per-user/$cleanup_user/bin:$HOME/.local/bin:$PATH"

CACHE_ROOT="${DISK_CLEANUP_CACHE:-${XDG_CACHE_HOME:-$HOME/.cache}/system-config}"
LOG="${DISK_CLEANUP_LOG:-$CACHE_ROOT/disk-cleanup.log}"
# 2026-09-23: an ordinary descendant of a symlinked .cache can be a cloud
# document directory. Only these local cache roots are eligible, with every
# component below HOME checked before even opening the cleanup log.
case "$CACHE_ROOT" in
  "$HOME/.cache/system-config"|"$HOME/Library/Caches/system-config") ;;
  *) echo "disk-cleanup: refusing cache root outside the local allowlist" >&2; exit 1 ;;
esac
component="$CACHE_ROOT"
while :; do
  [ ! -L "$component" ] || { echo "disk-cleanup: refusing symlinked cache ancestor: $component" >&2; exit 1; }
  [ "$component" != "$HOME" ] || break
  component=$(dirname "$component")
  [ "$component" != / ] || { echo "disk-cleanup: invalid home/cache relationship" >&2; exit 1; }
done
log_init "$LOG"
echo "disk-cleanup: logging to $LOG"
exec >>"$LOG" 2>&1

LOCK="$CACHE_ROOT/disk-cleanup.lock"
if ! single_flight_lock "$LOCK"; then
  echo "disk-cleanup: another run holds the lock (pid ${SFL_PID:-?}); skipping"
  exit 0
fi
trap 'single_flight_release "$LOCK"' EXIT

echo "── $(date '+%Y-%m-%d %H:%M:%S') disk cleanup ($MODE) ─────────────────"
echo "scope: regenerable system-config source copies and abandoned installer transfers only"

planned=0
removed=0
reclaimed=0
plan_remove() { # plan_remove <path> <why>
  local path=$1 why=$2 bytes
  bytes=$(/usr/bin/du -sk "$path" 2>/dev/null | /usr/bin/awk '{print $1 * 1024}' || echo 0)
  planned=$((planned + 1))
  if [ "$MODE" = apply ]; then
    # Each path comes from a fixed root and a filename pattern below.  `--`
    # keeps a strangely named but allowlisted cache entry from becoming an option.
    if /bin/rm -rf -- "$path"; then
      removed=$((removed + 1))
      reclaimed=$((reclaimed + bytes))
      echo "removed ($why): $path"
    else
      echo "could not remove ($why): $path"
    fi
  else
    echo "would remove ($why): $path"
  fi
}

# `src.sh` uses <copy>.lock while it materialises a writable input copy.  A
# lock always wins, even if an interrupted copy looks old: the next tools run
# owns recovery, and this job must not race it.
SRC_ROOT="$CACHE_ROOT/src"
PATHS_ENV="${DISK_CLEANUP_PATHS_ENV:-/etc/system-config/paths.env}"
if [ -r "$PATHS_ENV" ]; then
  # Rendered by nix-darwin and contains paths only.  The active hashes are
  # protected because directory mtime records a copy/build, never its last use.
  # shellcheck disable=SC1090
  . "$PATHS_ENV"
fi
is_current_source() { # is_current_source <copy-name>
  local name=$1 source hash
  for source in "${SC_SRC_USAGE_METER:-}" "${SC_SRC_STAY_AWAKE:-}" \
    "${SC_SRC_IPA_INSTALL:-}" "${SC_SRC_CLAUDE_SAFARI:-}" "${SC_SRC_ICLOUD_PHOTOS:-}"; do
    hash=${source#/nix/store/}; hash=${hash%%-*}
    [ -n "$hash" ] && case "$name" in *-"$hash") return 0 ;; esac
  done
  return 1
}
if [ -L "$SRC_ROOT" ]; then
  echo "kept (refusing symlinked source-cache root): $SRC_ROOT"
elif [ -d "$SRC_ROOT" ]; then
  while IFS= read -r -d '' entry; do
    base=${entry##*/}
    case "$base" in
      *-????????????????????????????????) ;;
      *) continue ;;
    esac
    # Nix base32 hashes are lower-case alphanumeric.  Keep a malformed name
    # for an operator rather than widening the cleaner's authority.
    printf '%s\n' "$base" | /usr/bin/grep -Eq '^[a-z0-9][a-z0-9-]*-[0-9a-z]{32}$' || continue
    if [ ! -r "$PATHS_ENV" ] || [ -z "${SC_SRC_USAGE_METER:-}" ]; then
      echo "kept (current source declarations unavailable): $entry"
      continue
    fi
    origin_marker="$entry/.sc-src-origin"
    if [ ! -f "$origin_marker" ] || [ -L "$origin_marker" ]; then
      echo "kept (no regular source ownership marker): $entry"
      continue
    fi
    origin=$(cat "$origin_marker")
    source_hash=${base##*-}
    case "$origin" in
      /nix/store/"$source_hash"-*) ;;
      *) echo "kept (source ownership marker mismatch): $entry"; continue ;;
    esac
    case "${origin#/nix/store/}" in
      */*) echo "kept (invalid source ownership marker): $entry"; continue ;;
    esac
    if is_current_source "$base"; then
      echo "kept (current declared source): $entry"
      continue
    fi
    if [ -e "$entry.lock" ] || [ -L "$entry.lock" ]; then
      echo "kept (active source-copy lock): $entry"
      continue
    fi
    plan_remove "$entry" "obsolete source copy aged 21+ days"
  done < <(/usr/bin/find "$SRC_ROOT" -mindepth 1 -maxdepth 1 -type d -mtime +20 -print0 2>/dev/null)
fi

# fetch-installers creates these names only for an in-progress transfer and
# atomically renames verified bytes to their manifest destination.  Finished
# installers, their stamps, and all host directories are outside this pattern.
INSTALLERS_ROOT="$CACHE_ROOT/installers"
if [ -L "$INSTALLERS_ROOT" ]; then
  echo "kept (refusing symlinked installer-cache root): $INSTALLERS_ROOT"
elif [ -d "$INSTALLERS_ROOT" ]; then
  while IFS= read -r -d '' entry; do
    plan_remove "$entry" "abandoned installer transfer"
  done < <(/usr/bin/find "$INSTALLERS_ROOT" -type f \( -name '.fetch-*' -o -name '*.repack' \) -mtime +2 -print0 2>/dev/null)
  while IFS= read -r -d '' entry; do
    plan_remove "$entry" "abandoned Xcode transfer directory"
  done < <(/usr/bin/find "$INSTALLERS_ROOT" -depth -type d -name '.fetch-xcode-*' -mtime +2 -print0 2>/dev/null)
fi

# These commands are their vendors' garbage collectors: they retain installed
# software and only discard cache entries their own metadata marks removable.
# They are apply-only because neither tool provides a useful mutation-free
# preview.  Set only by the fixture suite; normal scheduled runs always check.
if [ "${DISK_CLEANUP_SKIP_PACKAGE_CACHES:-0}" != 1 ]; then
  UV_BIN="${DISK_CLEANUP_UV_BIN:-uv}"
  NPM_BIN="${DISK_CLEANUP_NPM_BIN:-npm}"
  if [ "$MODE" = dry-run ]; then
    command -v "$UV_BIN" >/dev/null 2>&1 && echo "would run: uv cache prune (vendor-pruned dangling cache)"
    command -v "$NPM_BIN" >/dev/null 2>&1 && echo "would run: npm cache verify (vendor garbage collection)"
  else
    run_vendor_prune() { # run_vendor_prune <label> <command> [args...]
      local label=$1 out rc; shift
      out=$(mktemp "${TMPDIR:-/tmp}/disk-cleanup-vendor.XXXXXX") || return 1
      echo "── $label"
      if bounded_capture 60 1 "$out" "$@"; then
        cat "$out"
      else
        rc=$?; cat "$out"
        echo "$label returned $rc; continuing"
      fi
      rm -f "$out"
    }
    if command -v "$UV_BIN" >/dev/null 2>&1; then
      run_vendor_prune "uv cache prune" "$UV_BIN" cache prune
    fi
    if command -v "$NPM_BIN" >/dev/null 2>&1; then
      run_vendor_prune "npm cache verify" "$NPM_BIN" cache verify
    fi
  fi
fi

if [ "$MODE" = apply ]; then
  echo "done: removed $removed/$planned filesystem item(s), approximately $reclaimed bytes; vendor cache totals are logged separately"
else
  echo "done: would remove $planned item(s); rerun with --apply to perform this allowlisted plan"
fi
